# SPDX-License-Identifier: GPL-2.0-or-later
"""One cancellable local media request. stdout carries newline-delimited JSON."""
import base64
import json
import os
from fractions import Fraction
from pathlib import Path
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
                os.link(output, target)
            except FileExistsError:
                continue
            output.unlink()
            send(saved=str(target), token=identity(target.stat()))
            return
        raise ClipError("Too many copies. Move older clips and try again.")


def execute(action, source, token="", *params):
    if not source.is_absolute() or source.suffix.lower() != ".mp4":
        raise ClipError("Open a local MP4 screen recording.")
    fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ClipError("Open a regular MP4 file.")
        if action == "open":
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
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, StopIteration, ArithmeticError):
        send(error={"save": "Cannot save beside the recording. Check the file and folder.",
                    "copy": "Cannot copy. Check the saved file and clipboard."}.get(
                        sys.argv[1], "Cannot open recording. Check that the MP4 is available."))
