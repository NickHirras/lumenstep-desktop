# SPDX-License-Identifier: GPL-2.0-or-later
"""Use a private directory, ffmpeg and a VA-API encoder for the render tests."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import wave

sys.path.insert(1, str(Path(__file__).resolve().parents[1]))
import testenv
testenv.isolate()

import clip
import lumen_mcp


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

    def test_subtitles_follow_the_trim(self):
        segments = [dict(start_ms=0, end_ms=2000, text="Before"),
                    dict(start_ms=3000, end_ms=6500, text="Cut <b> & go\n\nnow --> here"),
                    dict(start_ms=7000, end_ms=3_607_250, text="Long phrase"),
                    dict(start_ms=3_700_000, end_ms=3_701_000, text="After")]
        self.assertEqual(clip.format_subtitles(segments, "srt", 4000, 3_605_500),
            "1\n00:00:00,000 --> 00:00:02,500\nCut <b> & go now → here\n\n"
            "2\n00:00:03,000 --> 01:00:01,500\nLong phrase\n")
        self.assertEqual(clip.format_subtitles(segments, "vtt", 4000, 6000),
            "WEBVTT\n\n00:00:00.000 --> 00:00:02.000\nCut &lt;b&gt; &amp; go now --&gt; here\n")
        # A phrase touching either boundary is outside it.
        self.assertEqual(clip.format_subtitles(segments, "vtt", 2000, 3000), "WEBVTT\n\n")
        self.assertEqual(clip.format_subtitles(segments, "srt", 6500, 7000), "")
        self.assertTrue(clip.format_subtitles(segments, "srt", -50).startswith("1\n00:00:00,000 --> 00:00:02,000"))
        with self.assertRaises(ValueError):
            clip.format_subtitles(segments, "ass")

    def test_chapters_start_at_zero(self):
        segments = [dict(start_ms=ms, end_ms=ms+4000, text=text) for ms, text in [
            (2500, "Introduction."), (8000, "Too soon."), (20000, "A sentence that"),
            (24000, "continues here."), (28000, "Next topic."), (3_700_000, "word " * 40)]]
        self.assertEqual(clip.format_chapters(segments).splitlines()[:2],
                         ["00:00 Introduction.", "00:20 A sentence that"])
        last = clip.format_chapters(segments).splitlines()[-1]
        self.assertRegex(last, r"^1:01:40 word .*word…$")
        self.assertLess(len(last), 75)
        self.assertEqual(clip.format_chapters(segments, 21000, 60000), "00:00 A sentence that\n")
        # A chapter never starts halfway through a sentence.
        self.assertEqual(clip.format_chapters(segments, 19000, 60000, 4500),
                         "00:00 A sentence that\n00:09 Next topic.\n")
        self.assertEqual(clip.format_chapters([]), "")

    def test_segments_map_to_exclusive_frames(self):
        media = dict(rate="25", frames=100, offset=.5)
        segments = clip.map_segments([(100, 540, "Early"), (1510, 2550, " Two\n words "),
                                      (2000, 2400, "[BLANK_AUDIO]"), (4400, 9000, "End"),
                                      (9000, 9000, "Past")], media)
        self.assertEqual([(s["text"], s["start_frame"], s["end_frame"]) for s in segments],
                         [("Early", 0, 1), ("Two words", 25, 52), ("End", 97, 100), ("Past", 99, 100)])

    def movie(self, audio=True):
        """Four seconds at 25 fps, encoded without a GPU."""
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=25:d=4",
                        *(["-f", "lavfi", "-i", "sine=d=4:r=48000", "-c:a", "aac"] if audio else []),
                        "-c:v", "mpeg4", "-threads", "2", self.source], check=True)
        return self.source

    def transcribing(self, **environment):
        """An isolated runtime and model folder, checked for leftovers."""
        runtime = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.addCleanup(lambda: self.assertEqual(list(runtime.glob("lumen-clip-*/")), []))
        self.enterContext(patch.dict(os.environ, {
            "XDG_RUNTIME_DIR": str(runtime), "XDG_DATA_HOME": str(runtime), "LUMEN_CLIP_TEST": "",
            "LUMEN_WHISPER_CLI": "", "LUMEN_WHISPER_MODEL": "", "LUMEN_WHISPER_DIR": "", **environment}))
        return runtime

    def test_transcribe_removes_private_audio(self):
        self.transcribing(LUMEN_CLIP_TEST="1")
        self.movie()
        seen = []
        extract = clip.extract_audio

        def record(fd, wav):
            extract(fd, wav)
            seen.append((wav, wav.stat().st_mode & 0o777, wav.parent.stat().st_mode & 0o777))
            with wave.open(str(wav)) as audio:
                self.assertEqual((audio.getnchannels(), audio.getframerate(), audio.getsampwidth()), (1, 16000, 2))
                self.assertAlmostEqual(audio.getnframes() / 16000, 4, delta=.1)

        with patch.object(clip, "extract_audio", record), patch.object(clip, "send") as send:
            clip.execute("transcribe", self.source)
        (wav, mode, folder), = seen
        self.assertEqual((mode, folder), (0o600, 0o700))
        self.assertFalse(wav.parent.exists())
        result = send.call_args.kwargs
        self.assertTrue(result["ok"] and result["audio"])
        self.assertEqual(result["duration_seconds"], 4)
        self.assertEqual([(s["start_frame"], s["end_frame"]) for s in result["segments"]],
                         [(0, 23), (25, 48), (50, 73), (75, 98)])
        # A failure cleans up too.
        with patch.object(clip, "map_segments", side_effect=ValueError), self.assertRaises(ValueError):
            clip.execute("transcribe", self.source)

    def test_silent_recording_starts_nothing(self):
        self.transcribing(LUMEN_CLIP_TEST="1")
        self.movie(audio=False)
        with patch.object(clip, "extract_audio") as extract, patch.object(clip, "find_whisper") as find:
            with self.source.open("rb") as stream:
                self.assertEqual(clip.transcribe(stream.fileno(), clip.probe(stream.fileno())),
                    dict(ok=True, audio=False, segments=[], note="Recording has no audio track."))
        extract.assert_not_called()
        find.assert_not_called()

    def test_whisper_command_and_cancellation(self):
        runtime = self.transcribing()
        self.movie()
        self.assertIn("speech model", self.command("transcribe", self.source)[0]["error"])
        model = runtime / "lumenstep/whisper/ggml-tiny.en.bin"
        model.parent.mkdir(parents=True)
        model.write_bytes(b"model")
        tool = runtime / "whisper-cli"
        tool.write_text(f"""#!{sys.executable}
import json, os, pathlib, stat, sys, time
args = sys.argv[1:]
value = lambda name: args[args.index(name)+1]
wav = pathlib.Path(value("-f"))
assert stat.S_IMODE(wav.stat().st_mode) == 0o600 and os.nice(0) >= 15
assert value("-t") == "6" and value("-m") == {str(model)!r} and value("-l") == "en"
print("whisper_print_progress_callback: progress =  50%", file=sys.stderr, flush=True)
if pathlib.Path({str(runtime / "hang")!r}).exists():
    time.sleep(30)
pathlib.Path(value("-of") + ".json").write_text(json.dumps(dict(transcription=[
    dict(offsets={{"from": 1000, "to": 2000}}, text=" Hello.")])))
""")
        tool.chmod(0o755)
        os.environ["LUMEN_WHISPER_CLI"] = str(tool)
        progress, result = self.command("transcribe", self.source)
        self.assertEqual(progress, dict(transcribed=50))
        self.assertEqual(result["segments"], [dict(start_ms=1000, end_ms=2000, text="Hello.",
                                                   start_frame=25, end_frame=50)])
        (runtime / "hang").touch()
        with subprocess.Popen([sys.executable, "-I", clip.__file__, "transcribe", self.source],
                              stdout=subprocess.PIPE) as job:
            self.assertIn(b"50", job.stdout.readline())
            self.assertEqual(len(list(runtime.glob("lumen-clip-*/audio.wav"))), 1)
            job.terminate()
            self.assertEqual(job.wait(timeout=5), 2)
        self.assertEqual(list(runtime.glob("lumen-clip-*/")), [])

    def test_exports_use_the_current_trim(self):
        self.movie()
        token = clip.identity(self.source.stat())
        segments = [dict(start_ms=1000, end_ms=2000, text="Hello"), dict(start_ms=3000, end_ms=3500, text="Bye")]

        def export(*args):
            result = subprocess.run([sys.executable, "-I", clip.__file__, args[0], self.source, token,
                                     *map(str, args[1:])], input=json.dumps(segments), text=True,
                                    capture_output=True, timeout=20)
            return json.loads(result.stdout)
        target = self.source.with_suffix(".vtt")
        target.write_text("old")
        self.assertEqual(export("subtitles", 30, 60, target), dict(exported=str(target)))
        self.assertEqual(target.read_text(), "WEBVTT\n\n00:00:00.000 --> 00:00:00.800\nHello\n")
        self.assertEqual(target.stat().st_mode & 0o777, 0o600)
        self.assertEqual(export("chapters", 0, 100), dict(chapters="00:00 Hello\n"))
        self.assertIn("No phrases", export("subtitles", 0, 10, target)["error"])
        self.assertIn(".vtt or .srt", export("subtitles", 0, 100, self.source)["error"])
        self.assertEqual(clip.identity(self.source.stat()), token)
        self.assertEqual(sorted(p.name for p in self.source.parent.iterdir()), ["Sample #1.mp4", "Sample #1.vtt"])

    @unittest.skipUnless(os.environ.get("LUMEN_CLIP_TEST_DEVICE"), "set a VA-API encoder node")
    def test_publishing_never_replaces_and_needs_no_hard_links(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(os, "link", side_effect=PermissionError):
            source, target = Path(tmp, "part"), Path(tmp, "Clip.mp4")
            source.write_bytes(b"new")
            clip.publish(source, target)
            self.assertEqual((target.read_bytes(), source.exists()), (b"new", False))
            source.write_bytes(b"newer")
            with self.assertRaises(FileExistsError):
                clip.publish(source, target)
            self.assertEqual(target.read_bytes(), b"new")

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

    def desktop_mcp(self, mode="safe", folders=None):
        """A private session whose thread has only the recording's folder attached."""
        home = self.source.parent / "home"
        (home / ".ssh").mkdir(parents=True, exist_ok=True)
        folder = home / "project"
        folder.mkdir(exist_ok=True)
        self.source = self.source.rename(folder / self.source.name)
        self.runtime = self.transcribing(LUMEN_CLIP_TEST="1")
        control = lumen_mcp.MCPController(runtime_dir=self.runtime, home_dir=home,
                                          pref_path=home / "mcp.json")
        self.addCleanup(control.shutdown)
        control.set_enabled(True)
        self.approvals, self.answer, self.outcomes = [], True, []
        token = control.register_session(
            thread_id="clip", mode_getter=lambda: mode, folders_getter=lambda: [str(folder)],
            permission_requester=lambda title, detail="", tool_name="": self.approvals.append(tool_name) or self.answer,
            outcome_recorder=self.outcomes.append)
        return control, lambda name, **args: control.execute_tool("clip_" + name, args, session_token=token)

    def test_mcp_transcribe(self):
        self.movie()
        control, tool = self.desktop_mcp()
        result = tool("transcribe_video", path=str(self.source))
        self.assertEqual({k: result[k] for k in ("ok", "path", "duration_seconds", "audio", "truncated")},
                         dict(ok=True, path=str(self.source), duration_seconds=4, audio=True, truncated=False))
        self.assertEqual(len(result["segments"]), 4)
        self.assertEqual(result["chapters_markdown"], "00:00 Welcome to the recording.\n")
        self.assertEqual(self.outcomes.pop(), dict(label="Open in Clip", action="open_clip", kind="open_clip",
                                                   app="Clip", path=str(self.source), icon="video"))
        # A match may run across two phrases.
        result = tool("transcribe_video", path=str(self.source), query="TO KEEP.  trim")
        self.assertEqual([s["start_ms"] for s in result["segments"]], [1000, 2000])
        self.assertEqual((result["total_matches"], self.outcomes.pop()["start_seconds"]), (2, 1))
        self.assertEqual(tool("transcribe_video", path=str(self.source), query="absent")["segments"], [])
        # A long transcript stays within the reply limit.
        (self.runtime / "lumen-clip-test.json").write_text(json.dumps(dict(segments=[
            dict(start_ms=i*100, end_ms=i*100+90, text=f"Phrase é {i} " + "word " * 12) for i in range(2000)])))
        result = tool("transcribe_video", path=str(self.source))
        self.assertTrue(result["truncated"])
        self.assertLessEqual(len(json.dumps(result, ensure_ascii=False).encode()), 65536)
        self.assertGreater(len(result["segments"]), 200)
        self.assertEqual(self.approvals, [])

    def test_mcp_scope_and_lock(self):
        self.movie()
        control, tool = self.desktop_mcp()
        outside = control.home_dir / "Videos/Outside.mp4"
        outside.parent.mkdir()
        outside.write_bytes(b"video")
        link = self.source.with_name("Link.mp4")
        link.symlink_to(outside)
        note = self.source.with_name("Note.txt")
        note.write_text("text")
        with patch.object(lumen_mcp, "run_clip_helper") as run:
            for name in ("transcribe_video", "export_subtitles", "open_trim_draft"):
                for path in (outside, link):
                    with self.assertRaisesRegex(PermissionError, "outside"):
                        tool(name, path=str(path))
                with self.assertRaisesRegex(PermissionError, "credential"):
                    tool(name, path=str(control.home_dir / ".ssh/key.mp4"))
                with self.assertRaisesRegex(ValueError, "MP4"):
                    tool(name, path=str(note))
                with self.assertRaises(FileNotFoundError):
                    tool(name, path=str(note.with_name("Missing.mp4")))
            for path in (outside.with_suffix(".vtt"), control.home_dir / ".ssh/config.vtt"):
                with self.assertRaises(PermissionError):
                    tool("export_subtitles", path=str(self.source), output_path=str(path))
            (self.runtime / "locked").touch()
            for name in ("transcribe_video", "export_subtitles", "open_trim_draft"):
                with self.assertRaisesRegex(PermissionError, "locked"):
                    tool(name, path=str(self.source))
            (self.runtime / "locked").unlink()
            run.assert_not_called()
        # Locking during a job stops it, and its private audio goes too.
        (self.runtime / "lumen-clip-test.json").write_text('{"delay": 20}')
        started = time.monotonic()

        def lock_once_running():
            if list(self.runtime.glob("lumen-clip-*/audio.wav")):
                (self.runtime / "locked").touch()
            return (self.runtime / "locked").exists()
        with self.assertRaisesRegex(PermissionError, "locked"):
            lumen_mcp.run_clip_helper("transcribe", self.source, stopped=lock_once_running)
        self.assertLess(time.monotonic() - started, 6)
        self.assertEqual(list(self.runtime.glob("lumen-clip-*/")), [])

    def test_mcp_export_needs_approval(self):
        self.movie()
        control, tool = self.desktop_mcp()
        token = clip.identity(self.source.stat())
        target = self.source.with_suffix(".vtt")
        self.answer = False
        with self.assertRaisesRegex(PermissionError, "declined"):
            tool("export_subtitles", path=str(self.source))
        self.assertEqual((self.approvals, target.exists()), (["clip_export_subtitles"], False))
        self.answer = True
        result = tool("export_subtitles", path=str(self.source), start_seconds=1, end_seconds=2.5)
        self.assertEqual((result["path"], result["cues"], result["format"]), (str(target), 2, "vtt"))
        self.assertEqual(target.read_text(), "WEBVTT\n\n00:00:00.000 --> 00:00:00.900\nChoose the part to keep.\n"
                                             "\n00:00:01.000 --> 00:00:01.500\nTrim to a phrase.\n")
        self.assertEqual([o["action"] for o in self.outcomes], ["reveal_file", "open_clip"])
        self.assertEqual(self.outcomes[1]["path"], str(self.source))
        with self.assertRaises(FileExistsError):
            tool("export_subtitles", path=str(self.source))
        with self.assertRaises(FileExistsError):
            tool("export_subtitles", path=str(self.source), overwrite="yes")
        tool("export_subtitles", path=str(self.source), overwrite=True)
        self.assertEqual(target.read_text().count("-->"), 4)
        srt = tool("export_subtitles", path=str(self.source), output_path=str(target.with_name("Notes.srt")))
        self.assertTrue(Path(srt["path"]).read_text().startswith("1\n00:00:00,000 --> "))
        for bad in (dict(output_path=str(target.with_name("run.sh"))), dict(format="srt", output_path=str(target)),
                    dict(start_seconds=3, end_seconds=2), dict(start_seconds=9), dict(start_seconds=True)):
            with self.assertRaises((ValueError, FileExistsError)):
                tool("export_subtitles", path=str(self.source), **bad)
        self.assertEqual(clip.identity(self.source.stat()), token)
        control.set_allow_external_clis(True)
        with self.assertRaisesRegex(PermissionError, "approval"):
            control.execute_tool("clip_export_subtitles", dict(path=str(self.source)))

    def test_mcp_trim_draft_and_outcome(self):
        from assistant_broker import AssistantBroker
        self.movie()
        control, tool = self.desktop_mcp()
        token = clip.identity(self.source.stat())
        launched = []

        def popen(command, **options):
            launched.append(command)
            return Mock()
        spawn = subprocess.Popen
        self.enterContext(patch.object(lumen_mcp.subprocess, "Popen",
            lambda command, **options: popen(command) if command[0].endswith("LumenClip") else spawn(command, **options)))
        found = lumen_mcp._clip_file
        self.enterContext(patch.object(lumen_mcp, "_clip_file",
            lambda name: Path("/opt/LumenClip.app/LumenClip") if name == "LumenClip" else found(name)))
        live = self.enterContext(patch.object(control, "_dbus_app_mcp_perform", return_value=None))
        result = tool("open_trim_draft", path=str(self.source), start_seconds=1, end_seconds=99)
        self.assertEqual((result["opened"], result["start_seconds"], result["end_seconds"]), ("launched", 1, 4))
        self.assertEqual(launched.pop()[1:6], [str(self.source), "-StartSeconds", "1.000", "-EndSeconds", "4.000"])
        self.assertEqual(self.approvals, [])
        live.return_value = dict(ok=True)
        self.assertEqual(tool("open_trim_draft", path=str(self.source))["opened"], "updated")
        self.assertEqual(live.call_args.args[1:], ("show", dict(path=str(self.source))))
        live.return_value = dict(ok=False, error="Clip is busy.")
        with self.assertRaisesRegex(RuntimeError, "busy"):
            tool("open_trim_draft", path=str(self.source), start_seconds=1)
        self.assertEqual(launched, [])
        live.return_value = dict(ok=False, other_recording=True)
        self.assertEqual(tool("open_trim_draft", path=str(self.source), end_seconds=2)["opened"], "launched")
        self.assertEqual(launched.pop()[2:6], ["-StartSeconds", "0.000", "-EndSeconds", "2.000"])
        self.assertEqual(clip.identity(self.source.stat()), token)

        desktop = Mock()
        desktop.mcp._dbus_app_mcp_perform.return_value = None
        broker = AssistantBroker(desktop, runtime_dir=self.runtime, out_dir=self.runtime, home_dir=control.home_dir,
                                 pref_path=control.home_dir / "assistant.json",
                                 threads_path=control.home_dir / "threads.json", personal=True)
        self.addCleanup(broker.shutdown)
        thread = broker.threads[0]
        thread["messages"] = [dict(id="m", role="assistant", text="", tools=[])]
        plain = dict(self.outcomes[0])
        del plain["start_seconds"], plain["end_seconds"]
        for outcome in (plain, *self.outcomes):
            broker._record_turn_outcome(thread["id"], "m", outcome)
        chip, = thread["messages"][0]["outcomes"]
        self.assertEqual((chip["label"], chip["start_seconds"], chip["end_seconds"]), ("Open in Clip", 0, 2))
        self.assertTrue(broker.activate_outcome(thread["id"], chip)["ok"])
        self.assertEqual(launched.pop()[1:6], [str(self.source), "-StartSeconds", "0.000", "-EndSeconds", "2.000"])
        self.source.unlink()
        missing = broker.activate_outcome(thread["id"], chip)
        self.assertFalse(missing["ok"])
        self.assertIn("no longer", missing["error"])
        self.assertEqual((thread["status"], launched), (missing["error"], []))


if __name__ == "__main__":
    unittest.main()
