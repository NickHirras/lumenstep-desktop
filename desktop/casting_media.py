# SPDX-License-Identifier: GPL-2.0-or-later
"""Casting media helpers: screen capture commands, the pipelines that pack the
screen for a media player, the Cast Streaming process, and IP-allowlisted,
capability-token HTTP streaming (range MP4, live fMP4, HLS).
"""
from __future__ import annotations

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import mimetypes
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import subprocess
import sys
import threading
import time
from typing import Callable

# Width, height, frames a second, bits a second.
QUALITY_PRESETS = {
    '1080p60': (1920, 1080, 60, 5500000),
    '1080p30': (1920, 1080, 30, 4000000),
    '720p30': (1280, 720, 30, 2500000),
}

_RANGE_RE = re.compile(r'^bytes=(\d*)-(\d*)$')
_CONTENT_TYPES = {
    '.mp4': 'video/mp4',
    '.m4v': 'video/mp4',
    '.mov': 'video/quicktime',
    '.mkv': 'video/x-matroska',
    '.webm': 'video/webm',
    '.avi': 'video/x-msvideo',
    '.ts': 'video/mp2t',
    '.m2ts': 'video/mp2t',
    '.mts': 'video/mp2t',
    '.ogv': 'video/ogg',
    '.m3u8': 'application/vnd.apple.mpegurl',
    '.mp3': 'audio/mpeg',
    '.flac': 'audio/flac',
    '.m4a': 'audio/mp4',
    '.m4b': 'audio/mp4',
    '.aac': 'audio/aac',
    '.wav': 'audio/wav',
    '.ogg': 'audio/ogg',
    '.oga': 'audio/ogg',
    '.opus': 'audio/opus',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.png': 'image/png',
    '.webp': 'image/webp',
    '.gif': 'image/gif',
}


def guess_content_type(path_or_url: str, fallback: str = 'application/octet-stream') -> str:
    clean = (path_or_url or '').split('?', 1)[0].split('#', 1)[0]
    ext = Path(clean).suffix.lower()
    if ext in _CONTENT_TYPES:
        return _CONTENT_TYPES[ext]
    guessed, _ = mimetypes.guess_type(clean)
    return guessed or fallback


def route_local_ip(peer_ip: str) -> str:
    """Select the local IPv4 address used to reach peer_ip without transmitting packets."""
    if not peer_ip or peer_ip in ('127.0.0.1', '::1', 'localhost'):
        return '127.0.0.1'
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect((peer_ip, 80))
        return sock.getsockname()[0]
    except OSError:
        return '127.0.0.1'
    finally:
        sock.close()


def screencast_binary() -> str | None:
    for candidate in (
        os.getenv('LUMEN_SCREENCAST') or '',
        '/opt/lumen/lumen-screencast',
        '/usr/lib/lumenstep/opt/lumen/lumen-screencast',
    ):
        if candidate and os.access(candidate, os.X_OK):
            return candidate
    return shutil.which('lumen-screencast')


def screencast_command(
    video: tuple[int, int, int, int],
    *,
    source_mode: str = 'screen',
    output_name: str = '',
    region: tuple[int, int, int, int] | None = None,
    options: tuple[str, ...] = (),
) -> list[str] | None:
    """lumen-screencast for one display or one window's part of it, as H.264
    fitted inside the width and height of `video`. The compositor's frames stay
    on the GPU from capture to encoder where the computer allows it. None when
    the helper is not installed."""
    binary = screencast_binary()
    if not binary:
        return None
    width, height, fps, bitrate = video
    cmd = [binary, '--h264', '--size', f'{width}x{height}', '--fps', str(fps),
           '--bitrate', str(bitrate), '--cursor', '1', '--inhibit-idle', *options]
    if source_mode == 'window' and region is not None:
        x, y, w, h = region
        cmd.extend(['--region', f'{int(x)},{int(y)},{int(w)},{int(h)}'])
    elif output_name:
        cmd.extend(['--output', output_name])
    return cmd


def probe_screencast(command: list[str]) -> tuple[int, int, str, str] | None:
    """The picture's width and height, the encoder and its render node ('-' for
    software) that `command` would use."""
    try:
        raw = subprocess.check_output(
            [*command, '--probe'], text=True, stdin=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, timeout=6.0,
        ).split()
        width, height, encoder, node = int(raw[0]), int(raw[1]), raw[2], raw[3]
    except (OSError, ValueError, IndexError, subprocess.SubprocessError):
        return None
    return (width, height, encoder, node) if width > 0 and height > 0 else None


_ENCODER_LABEL: tuple[float, str] | None = None


def screencast_encoder_label() -> str:
    """What encodes the screen on this computer, for Settings."""
    global _ENCODER_LABEL
    now = time.monotonic()
    if _ENCODER_LABEL is not None and now < _ENCODER_LABEL[0]:
        return _ENCODER_LABEL[1]
    command = screencast_command(QUALITY_PRESETS['1080p30'])
    found = probe_screencast(command) if command else None
    label = 'Software (H.264)'
    if found is not None and found[2] == 'h264_vaapi':
        label = f'Hardware VA-API ({Path(found[3]).name})'
    # An answer holds for the session. No answer may be a compositor still starting.
    _ENCODER_LABEL = (now + (86400.0 if found is not None else 30.0), label)
    return label


class _CastHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class CastMediaServer:
    """Per-session capability-token HTTP server restricted to the casting peer IP."""

    def __init__(self, local_ip: str = '127.0.0.1', allowed_peer_ip: str = '127.0.0.1', port: int = 0):
        self.local_ip = local_ip
        self.allowed_peers = frozenset({ip for ip in (allowed_peer_ip, '127.0.0.1', local_ip) if ip})
        self._lock = threading.Lock()
        self._token = secrets.token_urlsafe(32)
        self._files: dict[str, tuple[Path, str]] = {}
        self._hls_dirs: dict[str, Path] = {}
        self._live_streams: dict[str, tuple[Callable[[], subprocess.Popen | None], str]] = {}
        self._active_procs: set[subprocess.Popen] = set()
        self._server = _CastHTTPServer((local_ip, port), self._make_handler())
        self.port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True, name='cast-http')
        self._thread.start()

    @property
    def token(self) -> str:
        with self._lock:
            return self._token

    def base_url(self) -> str:
        return f'http://{self.local_ip}:{self.port}'

    def rotate_token(self) -> str:
        with self._lock:
            self._token = secrets.token_urlsafe(32)
            self._files.clear()
            self._hls_dirs.clear()
            self._live_streams.clear()
            return self._token

    def register_file(self, path: str | Path, content_type: str | None = None) -> str:
        file_path = Path(path).resolve()
        ext = file_path.suffix.lower() or '.bin'
        ctype = content_type or guess_content_type(str(file_path))
        route = f'file{ext}'
        with self._lock:
            self._files[route] = (file_path, ctype)
            tok = self._token
        return f'{self.base_url()}/cast/{tok}/{route}'

    def register_hls_dir(self, directory: str | Path, playlist_name: str = 'live.m3u8') -> str:
        hls_path = Path(directory).resolve()
        with self._lock:
            self._hls_dirs['hls'] = hls_path
            tok = self._token
        return f'{self.base_url()}/cast/{tok}/hls/{playlist_name}'

    def register_live_stream(
        self,
        factory: Callable[[], subprocess.Popen | None],
        *,
        route: str = 'live.mp4',
        content_type: str = 'video/mp4',
    ) -> str:
        with self._lock:
            self._live_streams[route] = (factory, content_type)
            tok = self._token
        return f'{self.base_url()}/cast/{tok}/{route}'

    def revoke(self) -> None:
        self.rotate_token()
        with self._lock:
            procs = list(self._active_procs)
            self._active_procs.clear()
        for proc in procs:
            _stop_process(proc)

    def close(self) -> None:
        self.revoke()
        try:
            self._server.shutdown()
            self._server.server_close()
        except OSError:
            pass
        if self._thread.is_alive():
            self._thread.join(timeout=1.5)

    def _make_handler(self):
        srv = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.1'

            def setup(self):
                super().setup()
                try:
                    self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                except OSError:
                    pass

            def log_message(self, format, *args):
                # Never log capability tokens or local file paths.
                return

            def _send_common(self, status: int, content_type: str, length: int | None = None,
                             extra_headers: dict[str, str] | None = None) -> None:
                self.send_response(status)
                self.send_header('Content-Type', content_type)
                self.send_header('Access-Control-Allow-Origin', '*')
                self.send_header('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS')
                self.send_header('Access-Control-Allow-Headers', 'Range')
                if length is not None:
                    self.send_header('Content-Length', str(length))
                if extra_headers:
                    for k, v in extra_headers.items():
                        self.send_header(k, v)
                self.end_headers()

            def do_OPTIONS(self):
                if self.client_address[0] not in srv.allowed_peers:
                    self.send_error(403)
                    return
                self._send_common(204, 'text/plain', 0)

            def do_HEAD(self):
                self._handle(head_only=True)

            def do_GET(self):
                self._handle(head_only=False)

            def _handle(self, *, head_only: bool):
                peer_ip = self.client_address[0]
                if peer_ip not in srv.allowed_peers:
                    self.send_error(403, 'Forbidden')
                    return
                clean_path = self.path.split('?', 1)[0]
                parts = clean_path.lstrip('/').split('/')
                if len(parts) < 3 or parts[0] != 'cast':
                    self.send_error(404)
                    return
                token = parts[1]
                rest = '/'.join(parts[2:])
                with srv._lock:
                    if not secrets.compare_digest(token, srv._token):
                        self.send_error(403, 'Invalid token')
                        return
                    file_entry = srv._files.get(rest)
                    live_entry = srv._live_streams.get(rest)
                    hls_dir = srv._hls_dirs.get(parts[2]) if len(parts) >= 4 else None
                    hls_rel = '/'.join(parts[3:]) if hls_dir is not None else ''

                if file_entry is not None:
                    self._serve_file(file_entry[0], file_entry[1], head_only=head_only)
                elif hls_dir is not None:
                    self._serve_hls(hls_dir, hls_rel, head_only=head_only)
                elif live_entry is not None:
                    self._serve_live(live_entry[0], live_entry[1], head_only=head_only)
                else:
                    self.send_error(404)

            def _serve_file(self, path: Path, content_type: str, *, head_only: bool):
                if not path.is_file():
                    self.send_error(404)
                    return
                total = path.stat().st_size
                rng_hdr = self.headers.get('Range')
                start, end = 0, max(0, total - 1)
                status = 200
                extra = {'Accept-Ranges': 'bytes'}
                if rng_hdr:
                    m = _RANGE_RE.match(rng_hdr.strip())
                    if not m:
                        self.send_response(416)
                        self.send_header('Content-Range', f'bytes */{total}')
                        self.send_header('Content-Length', '0')
                        self.end_headers()
                        return
                    s_raw, e_raw = m.group(1), m.group(2)
                    if s_raw == '' and e_raw:
                        suffix = int(e_raw)
                        start = max(0, total - suffix)
                        end = max(0, total - 1)
                    else:
                        start = int(s_raw) if s_raw else 0
                        end = int(e_raw) if e_raw else max(0, total - 1)
                    if total == 0 or start >= total or start > end:
                        self.send_response(416)
                        self.send_header('Content-Range', f'bytes */{total}')
                        self.send_header('Content-Length', '0')
                        self.end_headers()
                        return
                    end = min(end, total - 1)
                    status = 206
                    extra['Content-Range'] = f'bytes {start}-{end}/{total}'
                length = 0 if total == 0 else (end - start + 1)
                self._send_common(status, content_type, length, extra)
                if head_only or length == 0:
                    return
                try:
                    with path.open('rb') as fh:
                        fh.seek(start)
                        remaining = length
                        while remaining > 0:
                            chunk = fh.read(min(65536, remaining))
                            if not chunk:
                                break
                            self.wfile.write(chunk)
                            remaining -= len(chunk)
                except (BrokenPipeError, ConnectionResetError, OSError):
                    return

            def _serve_hls(self, hls_dir: Path, rel: str, *, head_only: bool):
                if not rel or '..' in Path(rel).parts or '/' in rel:
                    self.send_error(403)
                    return
                target = (hls_dir / rel).resolve()
                if target.parent != hls_dir or not target.is_file():
                    self.send_error(404)
                    return
                ctype = guess_content_type(str(target))
                size = target.stat().st_size
                self._send_common(200, ctype, size, {'Cache-Control': 'no-store'})
                if head_only:
                    return
                try:
                    with target.open('rb') as fh:
                        while True:
                            chunk = fh.read(65536)
                            if not chunk:
                                break
                            self.wfile.write(chunk)
                except (BrokenPipeError, ConnectionResetError, OSError):
                    return

            def _serve_live(self, factory: Callable[[], subprocess.Popen | None],
                            content_type: str, *, head_only: bool):
                if head_only:
                    self._send_common(200, content_type, None, {'Cache-Control': 'no-store'})
                    return
                proc = factory()
                if proc is None or proc.stdout is None:
                    self.send_error(503, 'Stream unavailable')
                    return
                with srv._lock:
                    srv._active_procs.add(proc)
                self.send_response(200)
                self.send_header('Content-Type', content_type)
                self.send_header('Cache-Control', 'no-store')
                self.send_header('Access-Control-Allow-Origin', '*')
                self.send_header('Connection', 'close')
                self.end_headers()
                try:
                    while True:
                        chunk = proc.stdout.read1(16384) if hasattr(proc.stdout, 'read1') else proc.stdout.read(16384)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        self.wfile.flush()
                except (OSError, ValueError):
                    pass                     # the player left, or the stream was stopped under it
                finally:
                    with srv._lock:
                        srv._active_procs.discard(proc)
                    _stop_process(proc)
                    self.close_connection = True

        return Handler


def _stop_process(proc: subprocess.Popen | None) -> None:
    if proc is None:
        return
    if proc.poll() is None:
        try:
            proc.terminate()
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            try:
                proc.kill()
                proc.wait(timeout=1.0)
            except OSError:
                pass
        except OSError:
            pass
    for pipe in (proc.stdin, proc.stdout):
        if pipe is not None:
            try:
                pipe.close()
            except OSError:
                pass


def pulse_monitor_available() -> bool:
    if not shutil.which('pactl'):
        return False
    try:
        res = subprocess.run(
            ['pactl', 'info'],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=1.5,
            check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


class ScreenCastPipeline:
    """The screen, or what plays on this computer, as a stream a media player
    takes: fragmented MP4 for Google Cast's player, HLS for AirPlay, RTP MPEG-TS
    for Miracast. lumen-screencast captures and encodes the picture at a steady
    rate. ffmpeg adds the sound and packs both without touching the picture.
    """

    def __init__(
        self,
        *,
        source_mode: str = 'screen',
        output_name: str = '',
        region: tuple[int, int, int, int] | None = None,
        quality: str = '1080p30',
        video: tuple[int, int, int, int] | None = None,
        baseline: bool = False,
        include_audio: bool = True,
        audio_track: bool = True,
        target_format: str = 'fmp4',
        hls_dir: Path | None = None,
        rtp_url: str = '',
        test_pattern: bool = False,
        ffmpeg_bin: str = 'ffmpeg',
    ):
        self.source_mode = source_mode
        self.output_name = output_name
        self.region = region
        # `video` is for a receiver that named its own size and rate.
        self.video = video or QUALITY_PRESETS.get(quality) or QUALITY_PRESETS['1080p30']
        self.baseline = baseline
        self.include_audio = include_audio      # the computer's sound, where it can be heard
        self.audio_track = audio_track          # False: no sound track at all
        self.target_format = target_format
        self.hls_dir = Path(hls_dir) if hls_dir is not None else None
        self.rtp_url = rtp_url
        self.test_pattern = test_pattern
        self.ffmpeg_bin = ffmpeg_bin
        self.capture_proc: subprocess.Popen | None = None
        self.ffmpeg_proc: subprocess.Popen | None = None
        self._lock = threading.Lock()

    @property
    def key_frame_interval(self) -> int:
        """In frames. An HLS segment starts at a key frame, and a player stays
        some segments behind, so short segments keep it closer to the present."""
        fps = self.video[2]
        return max(1, fps // 2) if self.target_format == 'hls' else fps

    def build_capture_cmd(self) -> list[str] | None:
        if self.test_pattern or self.source_mode == 'audio':
            return None
        options = ['--constant-rate', '--gop', str(self.key_frame_interval)]
        if self.target_format == 'rtp_mpegts':
            options.append('--pad')          # a Miracast sink is told one exact size
        if self.baseline:
            options.append('--baseline')
        return screencast_command(self.video, source_mode=self.source_mode, output_name=self.output_name,
                                  region=self.region, options=tuple(options))

    def build_ffmpeg_cmd(self, *, stdout_pipe: bool = False) -> list[str]:
        width, height, fps, bitrate = self.video
        has_pulse = self.include_audio and not self.test_pattern and pulse_monitor_available()
        cmd = [self.ffmpeg_bin, '-hide_banner', '-loglevel', 'error', '-nostdin']

        if self.source_mode == 'audio':
            if has_pulse:
                cmd.extend(['-f', 'pulse', '-i', '@DEFAULT_MONITOR@'])
            else:
                cmd.extend(['-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000'])
            cmd.extend(['-vn', '-c:a', 'aac', '-b:a', '160k', '-ac', '2', '-ar', '48000'])
            if self.target_format == 'hls' and self.hls_dir is not None:
                self.hls_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
                cmd.extend([
                    '-f', 'hls', '-hls_time', '0.5', '-hls_list_size', '4',
                    '-hls_flags', 'delete_segments+independent_segments',
                    str(self.hls_dir / 'live.m3u8'),
                ])
            else:
                cmd.extend(['-f', 'adts', 'pipe:1' if stdout_pipe else '-'])
            return cmd

        if self.test_pattern:
            # A picture made here, for checks on a computer with no screen to capture.
            cmd.extend(['-re', '-f', 'lavfi', '-i',
                        f'testsrc2=size={min(640, width)}x{min(360, height)}:rate={min(30, fps)}'])
        else:
            # H.264 as lumen-screencast writes it: its headers come first, so a
            # short look is enough. It writes each frame when it is due, and a
            # bare stream carries no times, so a frame's time is when it came.
            cmd.extend([
                '-probesize', '65536', '-analyzeduration', '0', '-fflags', '+nobuffer',
                '-thread_queue_size', '64', '-use_wallclock_as_timestamps', '1',
                '-f', 'h264', '-framerate', str(fps), '-i', 'pipe:0',
            ])

        if not self.audio_track:
            pass
        elif has_pulse:
            cmd.extend(['-thread_queue_size', '512', '-f', 'pulse', '-i', '@DEFAULT_MONITOR@'])
        else:
            # Google TV's Default Media Receiver (CC1AD845) expects an audio track
            # alongside live H.264 video; supply silent stereo AAC when muted/headless.
            cmd.extend(['-f', 'lavfi', '-i', 'anullsrc=channel_layout=stereo:sample_rate=48000'])

        if self.test_pattern:
            gop = str(self.key_frame_interval)
            cmd.extend([
                '-vf', 'format=yuv420p',
                '-c:v', 'libx264', '-threads', '2',
                '-preset', 'ultrafast', '-tune', 'zerolatency',
                '-profile:v', 'baseline', '-level', '4.1',
                '-b:v', str(bitrate), '-maxrate', str(bitrate), '-bufsize', str(bitrate),
                '-bf', '0', '-g', gop, '-keyint_min', gop, '-sc_threshold', '0',
            ])
        else:
            cmd.extend(['-c:v', 'copy'])

        cmd.extend(['-map', '0:v:0'])
        if self.audio_track:
            cmd.extend(['-map', '1:a:0', '-c:a', 'aac', '-b:a', '128k', '-ac', '2', '-ar', '48000'])
            if not self.test_pattern:
                cmd.append('-shortest')

        if self.target_format == 'hls' and self.hls_dir is not None:
            self.hls_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
            cmd.extend([
                '-f', 'hls',
                '-hls_time', '0.5',
                '-hls_list_size', '4',
                '-hls_flags', 'delete_segments+independent_segments',
                '-hls_segment_filename', str(self.hls_dir / 'seg_%05d.ts'),
                str(self.hls_dir / 'live.m3u8'),
            ])
        elif self.target_format == 'rtp_mpegts':
            cmd.extend([
                # A sink shows a frame this long after it arrives (twice the mux delay).
                '-muxdelay', '0.1',
                '-f', 'rtp_mpegts',
                '-mpegts_flags', '+resend_headers+pat_pmt_at_frames',
                self.rtp_url,
            ])
        else:
            cmd.extend([
                '-movflags', '+frag_keyframe+empty_moov+default_base_moof',
                '-frag_duration', '500000',
                '-flush_packets', '1',
                '-f', 'mp4',
                'pipe:1' if stdout_pipe else '-',
            ])
        return cmd

    def start(self, *, stdout_pipe: bool = False) -> subprocess.Popen:
        # A player that asks for the stream again gets a new one: the old one ends.
        self._stop_processes()
        with self._lock:
            capture_cmd = self.build_capture_cmd()
            stdin_src = subprocess.DEVNULL
            if capture_cmd is not None:
                # It stops when its input ends, so it cannot outlive this process.
                self.capture_proc = subprocess.Popen(
                    capture_cmd,
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                )
                stdin_src = self.capture_proc.stdout
            elif not self.test_pattern and self.source_mode != 'audio':
                raise RuntimeError('Part of casting is missing on this computer. Install LumenStep’s updates, then try again.')
            self.ffmpeg_proc = subprocess.Popen(
                self.build_ffmpeg_cmd(stdout_pipe=stdout_pipe),
                stdin=stdin_src,
                stdout=subprocess.PIPE if stdout_pipe else subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if self.capture_proc is not None and self.capture_proc.stdout is not None:
                # Allow ffmpeg to own the pipe read end cleanly.
                self.capture_proc.stdout.close()
            return self.ffmpeg_proc

    def wait_for_hls(self, timeout: float = 8.0) -> bool:
        if self.hls_dir is None:
            return False
        playlist = self.hls_dir / 'live.m3u8'
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if playlist.is_file() and playlist.stat().st_size > 0:
                return True
            if self.ffmpeg_proc is not None and self.ffmpeg_proc.poll() is not None:
                return False
            time.sleep(0.1)
        return False

    def _stop_processes(self) -> None:
        with self._lock:
            ff, self.ffmpeg_proc = self.ffmpeg_proc, None
            capture, self.capture_proc = self.capture_proc, None
        if capture is not None and capture.stdin is not None:
            try:
                capture.stdin.close()
            except OSError:
                pass
        _stop_process(capture)
        _stop_process(ff)

    def stop(self) -> None:
        self._stop_processes()
        if self.hls_dir is not None and self.hls_dir.exists():
            shutil.rmtree(self.hls_dir, ignore_errors=True)


def still_video(photo: Path, video: Path) -> None:
    """A photo as a few seconds of video, for a player that takes nothing else and is paused on it."""
    made = subprocess.run(
        ['ffmpeg', '-v', 'error', '-nostdin', '-y', '-framerate', '5', '-i', str(photo),
         '-vf', 'scale=w=min(iw\\,1920):h=min(ih\\,1080):force_original_aspect_ratio=decrease:force_divisible_by=2'
                ':out_range=tv,setsar=1,format=yuv420p,tpad=stop_mode=clone:stop_duration=4',
         '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '18', '-movflags', '+faststart', str(video)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=30.0)
    if made.returncode:
        raise RuntimeError('That photo could not be read.')


class MirroringProcess:
    """A mirroring sender in a process of its own: the media half of a Cast
    Streaming session (cast_streaming.py), which sends a burst of packets every
    10 ms and must never wait for the shell, or a whole AirPlay session of a
    screen (airplay_mirroring.py) or of sound (airplay_sound.py). Its events come back through `on_event`,
    with {'event': 'closed'} when it ends without having said why.
    """

    def __init__(self, config: dict, *, on_event: Callable[[dict], None], program: str = 'cast_streaming.py'):
        self.on_event = on_event
        self.error = ''
        self.code = ''                           # 'unavailable': this receiver takes no such stream
        self.sound = False                       # whether what plays on this computer travels with the picture
        self.stats: dict = {}
        self._settled = threading.Event()        # playing, failed or gone
        self._patience = 0.0                     # how much longer it may take: somebody is being asked there
        self._playing = False
        self._stopping = False
        self.proc = subprocess.Popen(
            [sys.executable, '-B', str(Path(__file__).with_name(program))],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        # The stream's keys go down the pipe, never onto a command line.
        self.proc.stdin.write(json.dumps(config, separators=(',', ':')) + '\n')
        self.proc.stdin.flush()
        self._reader = threading.Thread(target=self._read, daemon=True, name='cast-mirroring')
        self._reader.start()

    def _read(self) -> None:
        explained = False
        try:
            for line in self.proc.stdout:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                kind = event.get('event')
                if kind == 'stats':
                    self.stats = event
                    continue
                if kind == 'playing':
                    self._playing = True
                    self.sound = bool(event.get('sound'))
                elif kind == 'error':
                    self.error = str(event.get('message') or 'Screen mirroring stopped.')
                    self.code = str(event.get('code') or '')
                    explained = True
                elif kind == 'ended':
                    explained = True
                elif kind == 'waiting':
                    self._patience = float(event.get('seconds') or 0.0)
                if kind in ('playing', 'error', 'ended'):
                    self._settled.set()
                if not self._stopping:
                    self.on_event(event)
        except (OSError, ValueError):
            pass
        self._settled.set()
        if not explained and not self._stopping:
            self.on_event({'event': 'closed'})

    def wait_until_playing(self, timeout: float) -> bool:
        """True once the receiver has confirmed a first frame."""
        self._settled.wait(timeout)
        if self._patience:
            self._settled.wait(self._patience)
        return self._playing and not self.error

    def tell(self, do: str, value: float = 0.0) -> None:
        """Ask a session that takes orders for something."""
        try:
            self.proc.stdin.write(json.dumps({'do': do, 'value': value}) + '\n')
            self.proc.stdin.flush()
        except (OSError, ValueError):
            pass                             # it has ended, which its events say

    def stop(self) -> None:
        self._stopping = True
        proc = self.proc
        if not self._playing:
            proc.terminate()                 # it may be waiting for the receiver, and hears nothing else until then
        try:
            proc.stdin.close()               # the end of its input is the end of the session
        except OSError:
            pass
        for ask in (proc.terminate, proc.kill):
            try:
                proc.wait(timeout=3.0)
                break
            except subprocess.TimeoutExpired:
                ask()
        else:
            proc.wait()
        if threading.current_thread() is not self._reader:
            self._reader.join(timeout=2.0)
        proc.stdout.close()
