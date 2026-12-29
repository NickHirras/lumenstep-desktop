#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The recording bench's analysis, on a made-up recording whose answers are known."""
from __future__ import annotations

import testenv
testenv.isolate()

from array import array  # noqa: E402
import math  # noqa: E402
from pathlib import Path  # noqa: E402
import shutil  # noqa: E402
import subprocess  # noqa: E402
import tempfile  # noqa: E402
import unittest  # noqa: E402

import capture_bench as bench  # noqa: E402

FPS = 30
SECONDS = 10
WIDTH, HEIGHT, BLOCK = 320, 200, 8
FLASH_TIMES = (2, 4, 6, 8)
BASE_NS = 5_000_000_000_000
RATE = 48000


def number(frame):
    """A 60 Hz source recorded at 30: every other number."""
    return 2 * frame + 6


def presented_ns(n):
    return BASE_NS + (n - number(0)) * 1_000_000_000 // 60


def pointer_x(n):
    return 16 + (n * 7) % 280


def picture(frame):
    image = bytearray([36]) * (WIDTH * HEIGHT)

    def fill(x, y, width, height, value):
        for row in range(y, y + height):
            image[row * WIDTH + x:row * WIDTH + x + width] = bytes([value]) * width

    n = number(99 if frame == 100 else frame)     # One frame repeats the one before.
    if frame % FPS == 0 and frame // FPS in FLASH_TIMES:
        fill(0, BLOCK, WIDTH, HEIGHT - BLOCK, 255)
    bits = [True, False] + [bool(n >> (31 - i) & 1) for i in range(32)] + [bool(bin(n).count('1') % 2)]
    if frame == 150:
        bits[-1] = not bits[-1]                     # One frame cannot be read.
    for index, white in enumerate(bits):
        fill(index * BLOCK, 0, BLOCK, BLOCK, 255 if white else 0)
    fill(pointer_x(n), 140, 8, 12, 128)
    return bytes(image)


@unittest.skipUnless(shutil.which('ffmpeg') and shutil.which('ffprobe'), 'needs ffmpeg')
class SyntheticRecording(unittest.TestCase):
    def make(self, directory, audio_start, late):
        """A recording whose sound starts at `audio_start` and is `late` seconds late."""
        # Beeps are heard 30 ms before the flash, as capture-bench-beep centres them.
        onsets = [t - 0.03 + late - audio_start for t in FLASH_TIMES]
        sound = array('h', bytes(2 * RATE * SECONDS))
        for onset in onsets:
            first = round(onset * RATE)
            for i in range(RATE * 60 // 1000):
                sound[first + i] = round(16384 * math.cos(2 * math.pi * 1000 * i / RATE))
        (directory / 'sound.raw').write_bytes(sound.tobytes())
        video = directory / 'recording.mp4'
        encoder = subprocess.Popen(
            ['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pixel_format', 'gray',
             '-video_size', f'{WIDTH}x{HEIGHT}', '-framerate', str(FPS), '-i', 'pipe:0',
             '-f', 's16le', '-ar', str(RATE), '-ac', '1',
             '-i', str(directory / 'sound.raw'), '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '22',
             '-pix_fmt', 'yuv420p', '-af', f'asetpts=PTS+{round(audio_start * RATE)}', '-c:a', 'aac', '-b:a', '160k', '-ac', '2', str(video)],
            stdin=subprocess.PIPE)
        for frame in range(FPS * SECONDS):
            encoder.stdin.write(picture(frame))
        encoder.stdin.close()
        self.assertEqual(encoder.wait(), 0)

        flashes = {number(t * FPS) for t in FLASH_TIMES}
        lines = [f'# surface={WIDTH}x{HEIGHT} block={BLOCK} strip_blocks=35 pointer_step=7 every=1',
                 'n,commit_ns,presented_ns,refresh_ns,flags,flash,ptr_x']
        lines += [f'{n},{presented_ns(n) - 1000},{presented_ns(n)},0,0,{int(n in flashes)},{pointer_x(n)}'
                  for n in range(number(0), number(FPS * SECONDS - 1) + 1)]
        (directory / 'client.csv').write_text('\n'.join(lines) + '\n')
        beeps = ['k,intended_ns,write_ns,latency_us']
        for k, t in enumerate(FLASH_TIMES):
            heard = presented_ns(number(t * FPS)) - 30_000_000
            beeps.append(f'{k},{heard + 30_000_000},{heard - 12_000_000},12000')
        (directory / 'beep.csv').write_text('\n'.join(beeps) + '\n')
        report = bench.analyze(video, directory / 'client.csv', directory / 'beep.csv', FPS)
        self.assertNotIn('error', report)
        self.assertNotIn('warning', report)
        return report

    def check_sound(self, report, audio_start, late):
        av = report['av']
        self.assertEqual(av['offset_ms']['count'], len(FLASH_TIMES), av)
        self.assertEqual(av['offset_all_beeps_ms']['count'], len(FLASH_TIMES), av)
        for t, pair in zip(FLASH_TIMES, av['pairs']):
            self.assertAlmostEqual(pair['flash_pts'], t, delta=0.005)
            self.assertAlmostEqual(pair['beep_pts'], t - 0.03 + late, delta=0.005)
            self.assertAlmostEqual(pair['offset_ms'], late * 1000, delta=5)
        self.assertAlmostEqual(av['offset_all_beeps_ms']['mean'], late * 1000, delta=20)
        self.assertAlmostEqual(av['offset_ms']['drift'], 0, delta=2)
        self.assertAlmostEqual(av['first_audio_pts'], audio_start, delta=0.025)
        self.assertAlmostEqual(av['first_video_pts'], 0, delta=0.001)

    def test_late_sound_frames_and_pointer(self):
        with tempfile.TemporaryDirectory() as directory:
            report = self.make(Path(directory), 0, 0.1)
        self.check_sound(report, 0, 0.1)
        frames = report['frames']
        self.assertEqual((frames['recorded'], frames['unreadable'], frames['repeated']), (300, 1, 1))
        self.assertEqual((frames['first_n'], frames['last_n']), (number(0), number(299)))
        self.assertEqual(frames['source'], number(299) - number(0) + 1)
        # Every other number, and the ones of the repeated and unreadable frames.
        self.assertEqual(frames['missing'], frames['source'] - 298)
        self.assertEqual(frames['n_delta_histogram'], {'2': 295, '4': 2})
        self.assertAlmostEqual(report['intervals_ms']['p99'], 1000 / FPS, delta=0.1)
        self.assertEqual(report['intervals_ms']['within_10_percent'], 1)
        # Only the repeated frame is off the source's timeline.
        self.assertAlmostEqual(report['timestamps_ms']['all_frames']['max'], 1000 / FPS, delta=0.1)
        self.assertAlmostEqual(report['timestamps_ms']['first_of_each_number']['max'], 0, delta=0.1)
        pointer = report['pointer']
        self.assertEqual(pointer['not_found'], 0, pointer)
        self.assertEqual(pointer['off_grid'], 0, pointer)
        # One step stays put, at the repeated frame, and the next makes it up.
        # The unreadable frame's pointer is where it should be all the same.
        self.assertEqual((pointer['step_histogram']['0'], pointer['step_histogram']['4']), (1, 1))
        self.assertEqual(sum(pointer['step_histogram'].values()), 299 - pointer['wraps'])

    def test_sound_track_that_starts_later(self):
        with tempfile.TemporaryDirectory() as directory:
            report = self.make(Path(directory), 0.25, 0.25)
        self.check_sound(report, 0.25, 0.25)


class Faults(unittest.TestCase):
    """What a report must say is not held, and what it must leave alone."""

    def report(self, **changes):
        report = {
            'frames': {'recorded': 600, 'unreadable': 0},
            'intervals_ms': {'nominal': 33.333, 'uneven': 0},
            'av': {'offset_all_beeps_ms': {'count': 9, 'min': -12.0, 'max': 31.0}},
            'run': {'fps': 30, 'recorded_wall_seconds': 20.1, 'helper_status': 0, 'ffmpeg_status': 0,
                    'resident_mb': {'helper': [200.0, 210.0]},
                    'helper_says': 'lumen-screencast: recorded 590 frames and 10 copies, 3 left out, 0 stalls'},
        }
        for path, value in changes.items():
            section, _, key = path.partition('__')
            report[section] = {**report[section], key: value} if key else value
        return report

    def test_a_recording_that_holds(self):
        self.assertEqual(bench.faults(self.report()), [])
        # Frames of the screen that the file left out are the computer's doing.
        self.assertEqual(bench.faults(self.report(frames={'recorded': 600, 'unreadable': 0, 'missing': 40})), [])
        self.assertEqual(bench.faults(self.report(av=None)), [])
        # ffmpeg keeps the file's index until the end, and nothing else may grow with the hours.
        hours = {'frames': {'recorded': 324000, 'unreadable': 0}, 'run__recorded_wall_seconds': 10800.0}
        self.assertEqual(bench.faults(self.report(**hours, run__resident_mb={'ffmpeg': [50.0, 300.0]})), [])
        self.assertEqual(len(bench.faults(self.report(**hours, run__resident_mb={'helper': [50.0, 300.0]}))), 1)

    def test_each_thing_that_is_not_held(self):
        for changes, word in (
                ({'intervals_ms': {'nominal': 33.333, 'uneven': 1}}, 'step'),
                ({'frames': {'recorded': 480, 'unreadable': 0}}, 'long'),
                ({'frames': {'recorded': 600, 'unreadable': 2}}, 'pixels'),
                ({'av': {'offset_all_beeps_ms': {'count': 9, 'min': -41.0, 'max': 0.0}}}, 'Sound'),
                ({'av': {'offset_all_beeps_ms': {'count': 9, 'min': 0.0, 'max': 61.0}}}, 'Sound'),
                ({'av': {'offset_all_beeps_ms': {'count': 0}}}, 'beep'),
                ({'run__ffmpeg_status': 1}, 'ffmpeg'),
                ({'run__helper_status': -9}, 'helper'),
                ({'run__resident_mb': {'helper': [200.0, 300.0]}}, 'grew'),
                ({'run__helper_says': 'lumen-screencast: recorded 1 frames, 0 left out, 2 stalls'}, 'stood still'),
                ({'run__ended_early': True}, 'ended'),
                ({'error': 'ValueError: no frames'}, 'read')):
            with self.subTest(changes=changes):
                found = bench.faults(self.report(**changes))
                self.assertEqual(len(found), 1, found)
                self.assertIn(word, found[0])


class Readers(unittest.TestCase):
    def test_strip(self):
        bits = [255, 0] + [255 if 5 >> (31 - i) & 1 else 0 for i in range(32)] + [0]
        self.assertEqual(bench.decode_strip(bytes(bits)), 5)
        self.assertIsNone(bench.decode_strip(bytes(bits[:-1] + [255])))
        self.assertIsNone(bench.decode_strip(bytes([0] + bits[1:])))

    def test_onsets_wait_for_quiet(self):
        samples = array('h', bytes(2 * RATE * 3))
        for first in (100, 100 + RATE // 4, 2 * RATE):
            samples[first] = 10000
        self.assertEqual(bench.onsets(samples), [100, 2 * RATE])


if __name__ == '__main__':
    unittest.main()
