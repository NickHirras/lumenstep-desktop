# SPDX-License-Identifier: GPL-2.0-or-later
"""Use a private directory, ffmpeg and a VA-API encoder for the render tests."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import clip


class ClipTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.source = Path(folder.name) / "Sample #1.mp4"
        self.source.write_bytes(b"original")
        self.token = clip.identity(self.source.stat())

    def command(self, *args):
        result = subprocess.check_output([sys.executable, "-I", clip.__file__,
                                          *map(str, args)], timeout=20)
        return [json.loads(line) for line in result.splitlines()]

    def test_missing_replaced_and_invalid(self):
        media = dict(width=320, height=180, frames=200)
        with patch.object(clip, "probe", return_value=media), patch.object(clip, "run_media") as run:
            for values in [(0, 201, 2, 0, 320, 160), (20, 20, 0, 0, 320, 180),
                           (0, 1, 2, 0, 320, 180), (0, 1, 0, 0, 301, 160)]:
                with self.assertRaises(clip.ClipError):
                    clip.execute("save", self.source, self.token, *values)
            self.source.unlink()
            self.assertIn("error", self.command("open", self.source)[0])
            self.source.write_bytes(b"different")
            for verb in ("preview", "copy", "save"):
                with self.assertRaises(clip.ClipError):
                    clip.execute(verb, self.source, self.token, 0, 1, 0, 0, 320, 180)
            run.assert_not_called()

    def test_changed_during_export(self):
        def replace(fd, media, start, end, output, crop):
            self.source.write_bytes(b"replacement")
            output.write_bytes(b"new")
        media = dict(width=320, height=180, frames=200, audio=False)
        with patch.object(clip, "probe", return_value=media), patch.object(clip, "run_media", replace):
            with self.assertRaises(clip.ClipError):
                clip.execute("save", self.source, self.token, 0, 200, 0, 0, 320, 180)
        self.assertEqual(list(self.source.parent.iterdir()), [self.source])

    def test_cancel_after_partial_output(self):
        def interrupted(fd, media, start, end, output, crop):
            output.write_bytes(b"partial")
            raise SystemExit(2)

        media = dict(width=320, height=180, frames=200, audio=False)
        with patch.object(clip, "probe", return_value=media), patch.object(clip, "run_media", interrupted):
            with self.assertRaises(SystemExit):
                clip.execute("save", self.source, self.token, 0, 200, 0, 0, 320, 180)
        self.assertEqual(list(self.source.parent.iterdir()), [self.source])
        self.assertEqual(clip.identity(self.source.stat()), self.token)

    def test_probe_hybrid_mp4_falls_back_to_format_duration_and_handles_na_fields(self):
        payload = json.dumps({
            "streams": [
                {
                    "codec_type": "video",
                    "width": 1920,
                    "height": 1080,
                    "avg_frame_rate": "30/1",
                    "nb_frames": "N/A",
                    "duration": "N/A",
                    "start_time": "N/A",
                },
                {"codec_type": "audio"},
            ],
            "format": {"duration": "7200.500000", "start_time": "0.000000"},
        }).encode("utf-8")
        with patch.object(clip.subprocess, "check_output", return_value=payload):
            info = clip.probe(0)
        self.assertEqual(info["frames"], 216015)
        self.assertEqual(info["fps"], 30.0)
        self.assertEqual(info["offset"], 0.0)
        self.assertTrue(info["audio"])

    @unittest.skipUnless(os.environ.get("LUMEN_CLIP_TEST_DEVICE"), "set a VA-API encoder node")
    def test_render(self):
        self.enterContext(patch.dict(os.environ, LUMEN_CLIP_REQUIRE_VAAPI="1"))
        device = os.environ["LUMEN_CLIP_TEST_DEVICE"]
        # Luma encodes frame number on the right. A 100 ms beep begins at 4.5 s.
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-filter_threads", "2",
                        "-init_hw_device", "vaapi=va:" + device,
                        "-f", "lavfi", "-i", "nullsrc=s=320x180:r=25:d=8,"
                        "geq=lum='if(lt(X,160),16,mod(N*17,200)+20)':cb=128:cr=128",
                        "-f", "lavfi", "-i", "sine=d=8:r=48000,volume='between(t,4.5,4.6)':eval=frame",
                        "-vf", "format=nv12,hwupload", "-c:v", "h264_vaapi", "-qp", "15",
                        "-c:a", "aac", self.source], check=True)
        info, = self.command("open", self.source)
        self.assertEqual(info["frames"], 200)
        token = info["token"]
        preview = self.command("preview", self.source, token, 100, 101)
        self.assertEqual(preview[0]["frame"], 100)
        self.assertTrue(preview[0]["image"].startswith("/9j/"))
        collision = self.source.with_name("Sample #1 - Clip.mp4")
        collision.write_bytes(b"keep")
        link = self.source.with_name("Sample #1 - Clip 2.mp4")
        link.symlink_to("missing")
        events = self.command("save", self.source, token, 100, 150, 160, 20, 160, 128)
        self.assertIn("saved", events[-1], events)
        saved = Path(events[-1]["saved"])
        self.assertEqual(saved.name, "Sample #1 - Clip 3.mp4")
        self.assertEqual(collision.read_bytes(), b"keep")
        self.assertTrue(link.is_symlink())
        self.assertEqual(clip.identity(self.source.stat()), token)
        self.assertEqual(clip.identity(saved.stat()), events[-1]["token"])
        self.assertEqual(saved.stat().st_mode & 0o077, 0)
        result, = self.command("open", saved)
        self.assertEqual((result["width"], result["height"], result["frames"], result["audio"]),
                         (160, 128, 50, True))
        stats = subprocess.run(["ffmpeg", "-hwaccel", "vaapi", "-hwaccel_device", device,
                                "-threads", "2", "-filter_threads", "2", "-i", saved,
                                "-vf", "signalstats,metadata=print:key=lavfi.signalstats.YAVG",
                                "-af", "silencedetect=n=-40dB:d=0.1", "-f", "null", "-"],
                               check=True, stderr=subprocess.PIPE, text=True).stderr
        values = re.findall(r"YAVG=([0-9.]+)", stats)
        self.assertEqual(len(values), 50)
        for i, value in enumerate(values):
            self.assertAlmostEqual(float(value), ((i+100)*17)%200+20, delta=3)
        self.assertAlmostEqual(float(re.search(r"silence_end: ([0-9.]+)", stats)[1]), .5, delta=.025)


if __name__ == "__main__":
    unittest.main()
