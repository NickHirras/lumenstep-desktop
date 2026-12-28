# SPDX-License-Identifier: GPL-2.0-or-later
"""One cancellable local media request. stdout carries newline-delimited JSON."""
import base64
from contextlib import contextmanager
import ctypes
import errno
import json
import math
import os
from fractions import Fraction
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time


class ClipError(Exception):
    pass


def send(**event):
    print(json.dumps(event), flush=True)


def identity(info):
    return f"{info.st_dev}:{info.st_ino}:{info.st_size}:{info.st_mtime_ns}:{info.st_ctime_ns}"


def check(path, expected):
    if identity(path.lstat()) != expected:
        raise ClipError("Recording changed. Reopen it before editing.")


def probe(fd):
    result = subprocess.check_output([
        "ffprobe", "-v", "error", "-protocol_whitelist", "file", "-f", "mov",
        "-show_entries", "format=duration,start_time:stream=codec_type,width,height,avg_frame_rate,"
        "nb_frames,duration,start_time:stream_side_data=rotation", "-of", "json",
        f"/proc/self/fd/{fd}"], pass_fds=(fd,), timeout=15)
    info = json.loads(result)
    streams = info["streams"]
    video = next(s for s in streams if s["codec_type"] == "video")
    rate = Fraction(video["avg_frame_rate"])
    width, height = video["width"], video["height"]
    fmt = info.get("format") or {}

    def opt_float(val, default=0.0):
        if val in (None, "N/A", ""):
            return default
        return float(val)

    raw_dur = video.get("duration")
    if raw_dur in (None, "N/A", ""):
        raw_dur = fmt.get("duration")
    raw_frames = video.get("nb_frames")
    if raw_frames not in (None, "N/A", ""):
        frames = int(raw_frames)
    elif raw_dur not in (None, "N/A", ""):
        frames = round(float(raw_dur) * rate)
    else:
        frames = 0
    offset = opt_float(video.get("start_time"), 0.0) - opt_float(fmt.get("start_time"), 0.0)
    if (not 0 < rate <= 240 or not 0 < frames < 2**31 or
            not 16 <= min(width, height) <= max(width, height) <= 16384 or
            any(s.get("rotation") for s in video.get("side_data_list", []))):
        raise ClipError("Unsupported recording. Open an unrotated screen capture.")
    return dict(width=width, height=height, frames=frames, rate=str(rate),
                fps=float(rate), offset=offset,
                audio=any(s["codec_type"] == "audio" for s in streams))


def devices():
    # Prefer integrated GPUs. A render node may support decode but lack an encoder.
    def external(node):
        flag = Path("/sys/class/drm", node.name, "device/boot_vga")
        try:
            return flag.read_text().strip() != "1"
        except OSError:
            return True
    nodes = sorted(Path("/dev/dri").glob("renderD*"), key=external)
    yield from (str(node) for node in nodes if os.access(node, os.R_OK | os.W_OK))
    if not os.environ.get("LUMEN_CLIP_REQUIRE_VAAPI"):
        yield None


def run_media(fd, media, start, end, output=None, crop=None):
    rate = Fraction(media["rate"])
    position = float(start / rate) + media["offset"]
    duration = float((end - start) / rate)
    for device in devices():
        cmd = ["ffmpeg", "-nostdin", "-v", "error", "-y", "-xerror", "-filter_threads", "2"]
        if device:
            cmd += ["-init_hw_device", "vaapi=va:" + device, "-hwaccel", "vaapi",
                    "-hwaccel_device", "va", "-filter_hw_device", "va"]
        cmd += ["-ss", f"{position:.9f}", "-threads", "3", "-protocol_whitelist", "file",
                "-f", "mov", "-i", f"/proc/self/fd/{fd}", "-t", f"{duration:.9f}",
                "-map", "0:v:0", "-map_metadata", "-1", "-map_chapters", "-1"]
        if output:
            x, y, w, h = crop
            filters = f"crop={w}:{h}:{x}:{y},setsar=1"
            if device:
                cmd += ["-vf", filters + ",format=nv12,hwupload", "-c:v", "h264_vaapi", "-qp", "20"]
            else:
                cmd += ["-vf", filters + ",format=yuv420p", "-c:v", "libx264",
                        "-threads", "4", "-preset", "veryfast", "-crf", "20"]
            cmd += ["-map", "0:a:0?", "-c:a", "aac", "-b:a", "160k",
                    "-movflags", "+faststart", "-progress", "pipe:1", str(output)]
        else:
            stride = max(1, round(rate / 12))
            cmd += ["-an", "-vf", f"select=not(mod(n\\,{stride})),"
                    "scale=w='min(1024,iw)':h='min(640,ih)':force_original_aspect_ratio=decrease",
                    "-fps_mode", "passthrough", "-frames:v", str((end-start+stride-1)//stride),
                    "-c:v", "mjpeg", "-threads", "2", "-q:v", "4", "-f", "mjpeg", "pipe:1"]
        with subprocess.Popen(cmd, pass_fds=(fd,), stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as proc:
            try:
                if output:
                    for line in proc.stdout:
                        if line.startswith(b"frame="):
                            send(completed=int(line.split(b"=")[1]))
                else:
                    count = preview(proc.stdout, start, end, stride, rate)
                if proc.wait() == 0 and (output or count):
                    return
            finally:
                if proc.poll() is None:
                    proc.kill()
    raise ClipError("Cannot save the clip. Check free space and recording format." if output
                    else "Cannot show this frame. Try another position.")


def preview(stream, start, end, stride, rate):
    pending = bytearray()
    frame = start
    while chunk := stream.read1(65536):
        pending.extend(chunk)
        while (index := pending.find(b"\xff\xd9")) >= 0:
            if frame == start:
                clock = time.monotonic()
            delay = clock + float((frame - start) / rate) - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            if frame < end:
                send(frame=frame, image=base64.b64encode(pending[:index+2]).decode())
            frame += stride
            del pending[:index+2]
    return frame - start


def save(source, fd, token, media, start, end, crop):
    x, y, w, h = crop
    if (min(x, y) < 0 or min(w, h) < 16 or any(n % 2 for n in crop)
            or x+w > media["width"] or y+h > media["height"]):
        raise ClipError("Choose an even crop inside the recording.")
    # Keep both on every collision, including dangling symlinks. The private
    # directory is on the destination filesystem, so publication is atomic.
    with tempfile.TemporaryDirectory(prefix=".clip-", dir=source.parent) as folder:
        output = Path(folder, "clip.mp4")
        run_media(fd, media, start, end, output, crop)
        with output.open("rb") as stream:
            result = probe(stream.fileno())
            os.fsync(stream.fileno())
        if (result["width"], result["height"], result["frames"], result["audio"]) != (
                w, h, end-start, media["audio"]):
            raise ClipError("The saved range could not be verified. Try another range.")
        check(source, token)
        # Completion wins a cancellation arriving after the publication point.
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        for n in range(1, 10001):
            suffix = "" if n == 1 else f" {n}"
            target = source.with_name(f"{source.stem} - Clip{suffix}.mp4")
            try:
                publish(output, target)
            except FileExistsError:
                continue
            send(saved=str(target), token=identity(target.stat()))
            return
        raise ClipError("Too many copies. Move older clips and try again.")


def publish(source, target):
    """Give the finished copy its name, never in place of a file that has it.

    A USB stick or a memory card often cannot hold two names for one file.
    """
    rename = getattr(ctypes.CDLL(None, use_errno=True), "renameat2", None)
    if rename and rename(-100, os.fsencode(source), -100, os.fsencode(target), 1) == 0:  # RENAME_NOREPLACE
        return
    if rename and ctypes.get_errno() == errno.EEXIST:
        raise FileExistsError(target)
    os.link(source, target)
    source.unlink()


def fixture():
    """Segments for offline tests, or None in an ordinary session."""
    folder = os.environ.get("XDG_RUNTIME_DIR")
    path = Path(folder, "lumen-clip-test.json") if folder else None
    if path and path.is_file():
        return json.loads(path.read_text())
    return {} if os.environ.get("LUMEN_CLIP_TEST") == "1" else None


def find_whisper():
    """The bundled whisper.cpp command and the best installed model."""
    commands = [os.environ.get("LUMEN_WHISPER_CLI"), "/usr/lib/lumenstep/opt/lumen/whisper-cli",
                "/opt/lumen/whisper-cli", shutil.which("whisper-cli")]
    command = next((c for c in commands if c and os.access(c, os.X_OK) and Path(c).is_file()), None)
    data = os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share"
    models = [Path(os.environ["LUMEN_WHISPER_MODEL"])] if os.environ.get("LUMEN_WHISPER_MODEL") else []
    for folder in (os.environ.get("LUMEN_WHISPER_DIR"), Path(data, "lumenstep/whisper"),
                   "/usr/share/lumenstep/whisper"):
        if folder:
            models += [Path(folder, name) for name in (
                "ggml-large-v3-turbo-q5_0.bin", "ggml-medium.en-q8_0.bin", "ggml-small.en-q8_0.bin")]
            models += sorted(Path(folder).glob("ggml-*.bin"))
    model = next((m for m in models if m.is_file() and m.stat().st_size), None)
    if not command or not model:
        raise ClipError("Install a speech model in System Settings → Input Devices → Voice Dictation, then try again.")
    return command, model


@contextmanager
def private_folder(size):
    """Hold a recording's audio. Neither cancellation nor failure leaves it behind."""
    def keep(action):
        signal.pthread_sigmask(action, {signal.SIGTERM})
    parent = os.environ.get("XDG_RUNTIME_DIR")
    if not parent or not os.access(parent, os.W_OK) or shutil.disk_usage(parent).free < size:
        parent = tempfile.gettempdir()
    keep(signal.SIG_BLOCK)
    folder = tempfile.mkdtemp(prefix="lumen-clip-", dir=parent)
    try:
        keep(signal.SIG_UNBLOCK)
        yield Path(folder)
    finally:
        keep(signal.SIG_BLOCK)
        shutil.rmtree(folder)
        keep(signal.SIG_UNBLOCK)


def polite(command):
    return ["nice", "-n", str(max(0, 15 - os.nice(0))), *map(str, command)]


def extract_audio(fd, wav):
    os.close(os.open(wav, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
    # Pad a late audio track so sample zero is the start of the container.
    result = subprocess.run(polite([
        "ffmpeg", "-nostdin", "-v", "error", "-y", "-protocol_whitelist", "file", "-f", "mov",
        "-i", f"/proc/self/fd/{fd}", "-map", "0:a:0", "-vn", "-af", "aresample=async=1:first_pts=0",
        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", "-f", "wav", wav]),
        pass_fds=(fd,), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode:
        raise ClipError("Cannot read the recording’s audio. Check free space and try again.")


def run_whisper(command, model, wav):
    """Return (start ms, end ms, text) for each phrase, reporting progress."""
    output = wav.with_suffix(".json")
    base = [command, "-m", model, "-f", wav, "-t", 6, "-np", "-pp", "-sns", "-ml", 64, "-sow",
            "-l", "en" if ".en" in model.name else "auto", "-oj", "-of", output.with_suffix("")]
    # A model may not fit in video memory. The processor always works.
    for extra in ([], ["-ng"]) if list(Path("/dev/dri").glob("renderD*")) else (["-ng"],):
        with subprocess.Popen(polite(base + extra), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.PIPE, text=True, errors="replace") as proc:
            try:
                for line in proc.stderr:
                    if found := re.search(r"progress\s*=\s*(\d+)%", line):
                        send(transcribed=min(100, int(found[1])))
                if proc.wait() == 0 and output.is_file():
                    phrases = json.loads(output.read_text(errors="replace"))["transcription"]
                    return [(p["offsets"]["from"], p["offsets"]["to"], p["text"]) for p in phrases]
            finally:
                if proc.poll() is None:
                    proc.kill()
    raise ClipError("Cannot transcribe this recording. Check the speech model and try again.")


def map_segments(phrases, media):
    """Place phrases on the video's frames. End frames are exclusive."""
    rate = Fraction(media["rate"])
    frames = media["frames"]
    late = round(media.get("offset", 0) * 1000)
    segments = []
    for start, end, text in phrases:
        text = " ".join("".join(c if c.isprintable() else " " for c in str(text)).split())
        # Whisper names sounds in brackets, for example [BLANK_AUDIO].
        if not text or re.fullmatch(r"[\[(*♪][^\])]*[\])*♪]", text):
            continue
        start = max(0, int(start) - late)
        end = max(start + 1, int(end) - late)
        first = min(frames - 1, math.floor(start * rate / 1000))
        segments.append(dict(start_ms=start, end_ms=end, text=text, start_frame=first,
                             end_frame=max(first + 1, min(frames, math.ceil(end * rate / 1000)))))
    return segments


def transcribe(fd, media):
    if not media["audio"]:
        return dict(ok=True, audio=False, segments=[], note="Recording has no audio track.")
    sample = fixture()
    if sample is None:
        command, model = find_whisper()
    elif sample.get("unavailable"):
        raise ClipError("Install a speech model in System Settings → Input Devices → Voice Dictation, then try again.")
    seconds = float(media["frames"] / Fraction(media["rate"]))
    with private_folder(seconds * 32000 + 2**26) as folder:
        wav = folder / "audio.wav"
        extract_audio(fd, wav)
        if sample is None:
            phrases = run_whisper(command, model, wav)
        else:
            time.sleep(sample.get("delay", 0))
            texts = ["Welcome to the recording.", "Choose the part to keep.",
                     "Trim to a phrase.", "Save the clip and its subtitles."]
            step = seconds * 1000 / len(texts)
            phrases = [(s["start_ms"], s["end_ms"], s["text"]) for s in sample["segments"]] \
                if "segments" in sample else [(round(i*step), round((i+.9)*step), text)
                                              for i, text in enumerate(texts)]
    segments = map_segments(phrases, media)
    result = dict(ok=True, audio=True, segments=segments)
    if not segments:
        result["note"] = "No speech found in this recording."
    return result


def trimmed(segments, start, end):
    """Yield (start, end, text) relative to a trim, omitting other phrases."""
    start = max(0, start)
    for item in segments:
        first, last = item["start_ms"], max(item["start_ms"] + 1, item["end_ms"])
        if last <= start or (end is not None and first >= end):
            continue
        last = last if end is None else min(last, end)
        yield round(max(first, start) - start), round(last - start), " ".join(item["text"].split())


def format_subtitles(segments, fmt="srt", trim_start_ms=0, trim_end_ms=None):
    """Format SubRip or WebVTT with the start of the trim at zero."""
    if fmt not in ("srt", "vtt"):
        raise ValueError("Choose srt or vtt.")

    def stamp(ms):
        text = f"{ms//3600000:02}:{ms//60000%60:02}:{ms//1000%60:02}"
        return f"{text}{',' if fmt == 'srt' else '.'}{ms%1000:03}"

    cues = []
    for start, end, text in trimmed(segments, trim_start_ms, trim_end_ms):
        if fmt == "vtt":
            text = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        else:
            text = text.replace("-->", "→")
        number = f"{len(cues)+1}\n" if fmt == "srt" else ""
        cues.append(f"{number}{stamp(start)} --> {stamp(max(start+1, end))}\n{text}\n")
    return ("WEBVTT\n\n" if fmt == "vtt" else "") + "\n".join(cues)


def format_chapters(segments, trim_start_ms=0, trim_end_ms=None, min_gap_ms=15000):
    """One line per chapter, starting at 00:00 as video sites require."""
    lines = []
    last = 0
    ended, complete = 0, True
    for start, end, text in trimmed(segments, trim_start_ms, trim_end_ms):
        # Wait for the end of a sentence or a pause, but not indefinitely.
        ready = complete or start - ended >= 500 or start - last >= 2 * min_gap_ms
        ended, complete = end, text.endswith((".", "?", "!", "…", "。", "？", "！"))
        if lines and (start - last < min_gap_ms or not ready):
            continue
        last = start if lines else 0
        seconds = last // 1000
        clock = f"{seconds//60%60:02}:{seconds%60:02}"
        if seconds >= 3600:
            clock = f"{seconds//3600}:{clock}"
        if len(text) > 60:
            text = text[:60].rsplit(" ", 1)[0].rstrip(",;:. ") + "…"
        lines.append(f"{clock} {text}\n")
    return "".join(lines)


def write_text(target, text, overwrite=False):
    """Publish a complete private file, keeping an existing one unless told otherwise."""
    fd, name = tempfile.mkstemp(prefix=".clip-", dir=target.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
        if overwrite:
            os.replace(name, target)
        else:
            os.link(name, target)
    finally:
        Path(name).unlink(missing_ok=True)


def export(action, source, media, start, end, target=""):
    """Format the segments on stdin for the current trim."""
    segments = json.load(sys.stdin)
    trim = [int(n) * 1000 / Fraction(media["rate"]) for n in (start, end)]
    if not any(trimmed(segments, *trim)):
        raise ClipError("No phrases between Start and End.")
    if action == "chapters":
        send(chapters=format_chapters(segments, *trim))
        return
    target = Path(target)
    fmt = target.suffix.lower()[1:]
    if fmt not in ("srt", "vtt") or not target.is_absolute():
        raise ClipError("Save subtitles as .vtt or .srt.")
    # The save panel has already asked about an existing file.
    write_text(target, format_subtitles(segments, fmt, *trim), overwrite=True)
    send(exported=str(target))


def execute(action, source, token="", *params):
    if not source.is_absolute() or source.suffix.lower() != ".mp4":
        raise ClipError("Open a local MP4 screen recording.")
    fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ClipError("Open a regular MP4 file.")
        if action == "open" or (action == "transcribe" and not token):
            token = identity(info)
        if token != identity(info):
            raise ClipError("Recording changed. Reopen it before editing.")
        if action == "copy":
            helper = Path("/usr/lib/lumenstep/copy-capture")
            if not helper.exists():
                helper = Path("/desktop/copy-capture")
            check(source, token)
            subprocess.run([helper, source], check=True, timeout=10, stdout=subprocess.DEVNULL)
            send(copied=True)
            return
        media = probe(fd)
        check(source, token)
        if action == "open":
            send(token=token, **media)
            return
        if action == "transcribe":
            result = transcribe(fd, media)
            check(source, token)
            send(**result, duration_seconds=float(media["frames"] / Fraction(media["rate"])))
            return
        if action in ("subtitles", "chapters"):
            export(action, source, media, *params)
            return
        start, end, *crop = map(int, params)
        if not 0 <= start < end <= media["frames"]:
            raise ClipError("Choose a range of at least one frame.")
        if action == "save":
            save(source, fd, token, media, start, end, crop)
        elif action == "preview":
            run_media(fd, media, start, end)
            check(source, token)
            send(done=True)
    finally:
        os.close(fd)


def cancel(*_):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise SystemExit(2)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, cancel)
    os.umask(0o077)
    os.nice(15)
    try:
        execute(sys.argv[1], Path(sys.argv[2]), *sys.argv[3:])
    except ClipError as error:
        send(error=str(error))
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, StopIteration, ArithmeticError,
            TypeError, AttributeError):
        send(error={"save": "Cannot save beside the recording. Check the file and folder.",
                    "copy": "Cannot copy. Check the saved file and clipboard.",
                    "transcribe": "Cannot transcribe. Check the recording and free space.",
                    "subtitles": "Cannot save subtitles. Check the folder and try again.",
                    "chapters": "Cannot make chapters. Transcribe the recording again."}.get(
                        sys.argv[1], "Cannot open recording. Check that the MP4 is available."))
