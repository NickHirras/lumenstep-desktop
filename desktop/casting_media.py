# SPDX-License-Identifier: GPL-2.0-or-later
"""Casting media helpers: VA-API H.264 encode probing, screen/audio pipelines,
and IP-allowlisted, capability-token HTTP streaming (range MP4, live fMP4, HLS).
"""
from __future__ import annotations

from functools import lru_cache
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import mimetypes
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import subprocess
import threading
import time
from typing import Callable

QUALITY_PRESETS = {
    '1080p60': (1920, 1080, 60, '5500k'),
    '1080p30': (1920, 1080, 30, '4000k'),
    '720p30': (1280, 720, 30, '2500k'),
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


def _test_vaapi_node(node: str, ffmpeg_bin: str = 'ffmpeg') -> bool:
    if not os.path.exists(node):
        return False
    cmd = [
        ffmpeg_bin, '-hide_banner', '-v', 'error',
        '-vaapi_device', node,
        '-f', 'lavfi', '-i', 'color=black:s=128x128:d=0.04',
        '-vf', 'format=nv12,hwupload',
        '-c:v', 'h264_vaapi', '-frames:v', '1',
        '-f', 'null', '-',
    ]
    try:
        res = subprocess.run(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2.5,
            check=False,
        )
        return res.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


_VAAPI_CACHE: dict[str, str | None] = {}


def probe_vaapi_h264_device(*, force_refresh: bool = False, ffmpeg_bin: str = 'ffmpeg') -> str | None:
    """Find a render node supporting H.264 VA-API encode (prefers iGPU renderD129 over Navi 24 renderD128)."""
    explicit = os.getenv('LUMEN_CAST_VAAPI_DEVICE') or os.getenv('LUMEN_VIDEO_DEVICE') or ''
    cache_key = f'{ffmpeg_bin}:{explicit}'
    if not force_refresh and cache_key in _VAAPI_CACHE:
        return _VAAPI_CACHE[cache_key]
    if not shutil.which(ffmpeg_bin):
        _VAAPI_CACHE[cache_key] = None
        return None
    candidates: list[str] = []
    if explicit:
        candidates.append(explicit)
    dri = Path('/dev/dri')
    if dri.is_dir():
        # Sort descending so renderD129 (680M VCN encoder) is probed before renderD128 (RX 6500M decode-only).
        nodes = sorted((str(p) for p in dri.glob('renderD*')), reverse=True)
        for node in nodes:
            if node not in candidates:
                candidates.append(node)
    chosen = None
    for node in candidates:
        if _test_vaapi_node(node, ffmpeg_bin=ffmpeg_bin):
            chosen = node
            break
    _VAAPI_CACHE[cache_key] = chosen
    return chosen


def screencopy_binary() -> str | None:
    for candidate in (
        os.getenv('LUMEN_SCREENCOPY') or '',
        '/opt/lumen/lumen-screencopy',
        '/usr/lib/lumenstep/opt/lumen/lumen-screencopy',
    ):
        if candidate and os.access(candidate, os.X_OK):
            return candidate
    return shutil.which('lumen-screencopy')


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
                except (BrokenPipeError, ConnectionResetError, OSError):
                    pass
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
    """Captures screen/window/audio and encodes for Google Cast fMP4, AirPlay HLS, or Miracast RTP/MPEG-TS."""

    def __init__(
        self,
        *,
        source_mode: str = 'screen',
        output_name: str = '',
        region: tuple[int, int, int, int] | None = None,
        quality: str = '1080p30',
        include_audio: bool = True,
        target_format: str = 'fmp4',
        hls_dir: Path | None = None,
        rtp_url: str = '',
        test_pattern: bool = False,
        ffmpeg_bin: str = 'ffmpeg',
    ):
        self.source_mode = source_mode
        self.output_name = output_name
        self.region = region
        self.quality = quality if quality in QUALITY_PRESETS else '1080p30'
        self.include_audio = include_audio
        self.target_format = target_format
        self.hls_dir = Path(hls_dir) if hls_dir is not None else None
        self.rtp_url = rtp_url
        self.test_pattern = test_pattern
        self.ffmpeg_bin = ffmpeg_bin
        self.screencopy_proc: subprocess.Popen | None = None
        self.ffmpeg_proc: subprocess.Popen | None = None
        self._lock = threading.Lock()

    def build_screencopy_cmd(self) -> list[str] | None:
        if self.test_pattern or self.source_mode == 'audio':
            return None
        binary = screencopy_binary()
        if not binary:
            return None
        _, _, fps, _ = QUALITY_PRESETS[self.quality]
        cmd = [binary, '--fps', str(fps), '--cursor', '1', '--inhibit-idle']
        if self.source_mode == 'window' and self.region is not None:
            x, y, w, h = self.region
            cmd.extend(['--region', f'{int(x)},{int(y)},{int(w)},{int(h)}'])
        elif self.output_name:
            cmd.extend(['--output', self.output_name])
        return cmd

    def probe_screencopy(self) -> tuple[int, int, str] | None:
        sc_cmd = self.build_screencopy_cmd()
        if sc_cmd is None:
            return None
        try:
            raw = subprocess.check_output(
                [*sc_cmd, '--probe'],
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=4.0,
            ).strip()
            w_s, h_s, pixfmt = raw.split()
            w, h = int(w_s), int(h_s)
            if w > 0 and h > 0 and re.match(r'^[a-z0-9_]+$', pixfmt):
                return (w, h, pixfmt)
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
        return None

    def build_ffmpeg_cmd(
        self,
        *,
        use_vaapi: bool = True,
        stdout_pipe: bool = False,
        raw_input: tuple[int, int, str] | None = None,
    ) -> list[str]:
        width, height, fps, bitrate = QUALITY_PRESETS[self.quality]
        gop = max(1, int(fps))
        vaapi_dev = probe_vaapi_h264_device(ffmpeg_bin=self.ffmpeg_bin) if (
            use_vaapi and self.source_mode != 'audio' and not self.test_pattern
        ) else None
        has_pulse = self.include_audio and not self.test_pattern and pulse_monitor_available()

        cmd = [self.ffmpeg_bin, '-hide_banner', '-loglevel', 'error', '-nostdin']
        if vaapi_dev:
            cmd.extend(['-vaapi_device', vaapi_dev])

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
            cmd.extend(['-re', '-f', 'lavfi', '-i', f'testsrc2=size={min(640, width)}x{min(360, height)}:rate={min(30, fps)}'])
        else:
            if raw_input is None:
                raise RuntimeError('Screen capture probe failed')
            in_w, in_h, in_fmt = raw_input
            cmd.extend([
                '-thread_queue_size', '64',
                '-f', 'rawvideo',
                '-pixel_format', in_fmt,
                '-video_size', f'{in_w}x{in_h}',
                '-framerate', str(fps),
                '-i', 'pipe:0',
            ])

        if has_pulse:
            cmd.extend(['-thread_queue_size', '512', '-f', 'pulse', '-i', '@DEFAULT_MONITOR@'])
        else:
            # Google TV's Default Media Receiver (CC1AD845) expects an audio track
            # alongside live H.264 video; supply silent stereo AAC when muted/headless.
            cmd.extend(['-f', 'lavfi', '-i', 'anullsrc=channel_layout=stereo:sample_rate=48000'])

        even_w = max(2, (min(640, width) if self.test_pattern else width) & ~1)
        even_h = max(2, (min(360, height) if self.test_pattern else height) & ~1)
        if vaapi_dev:
            cmd.extend([
                '-vf', f'scale={even_w}:{even_h}:force_original_aspect_ratio=decrease,pad={even_w}:{even_h}:(ow-iw)/2:(oh-ih)/2,format=nv12,hwupload',
                '-c:v', 'h264_vaapi', '-qp', '22', '-bf', '0', '-g', str(gop),
            ])
        else:
            cmd.extend([
                '-vf', f'scale={even_w}:{even_h}:force_original_aspect_ratio=decrease,pad={even_w}:{even_h}:(ow-iw)/2:(oh-ih)/2,format=yuv420p',
                '-c:v', 'libx264', '-threads', '6',
                '-preset', 'ultrafast', '-tune', 'zerolatency',
                '-profile:v', 'baseline', '-level', '4.1',
                '-b:v', bitrate, '-maxrate', bitrate, '-bufsize', bitrate,
                '-bf', '0', '-g', str(gop), '-keyint_min', str(gop), '-sc_threshold', '0',
            ])

        cmd.extend(['-map', '0:v:0', '-map', '1:a:0', '-c:a', 'aac', '-b:a', '128k', '-ac', '2', '-ar', '48000'])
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
        with self._lock:
            sc_cmd = self.build_screencopy_cmd()
            raw_input = None
            stdin_src = subprocess.DEVNULL
            if sc_cmd is not None:
                raw_input = self.probe_screencopy()
                if raw_input is None:
                    raise RuntimeError('Could not inspect the selected display or window.')
                self.screencopy_proc = subprocess.Popen(
                    sc_cmd,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                )
                stdin_src = self.screencopy_proc.stdout
            ff_cmd = self.build_ffmpeg_cmd(stdout_pipe=stdout_pipe, raw_input=raw_input)
            self.ffmpeg_proc = subprocess.Popen(
                ff_cmd,
                stdin=stdin_src,
                stdout=subprocess.PIPE if stdout_pipe else subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if self.screencopy_proc is not None and self.screencopy_proc.stdout is not None:
                # Allow ffmpeg to own the pipe read end cleanly.
                self.screencopy_proc.stdout.close()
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

    def stop(self) -> None:
        with self._lock:
            ff = self.ffmpeg_proc
            sc = self.screencopy_proc
            self.ffmpeg_proc = None
            self.screencopy_proc = None
        _stop_process(sc)
        _stop_process(ff)
        if self.hls_dir is not None and self.hls_dir.exists():
            shutil.rmtree(self.hls_dir, ignore_errors=True)
