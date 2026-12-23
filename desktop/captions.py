# SPDX-License-Identifier: GPL-2.0-or-later
"""Opt-in 100% offline system-wide On-Device Live Captions across GTK and AppKit shells."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import datetime
import importlib.util
import json
import math
import os
from pathlib import Path
import secrets
import shutil
import socket
import struct
import subprocess
import tempfile
import textwrap
import threading
import time

import dictation
import media

try:
    import appearance as _appearance_mod
except ImportError:  # pragma: no cover
    _appearance_mod = None

try:
    import cairo
    import gi
    gi.require_version('Atk', '1.0')
    gi.require_version('Gdk', '3.0')
    gi.require_version('Gio', '2.0')
    gi.require_version('Gtk', '3.0')
    gi.require_version('GtkLayerShell', '0.1')
    gi.require_version('Pango', '1.0')
    gi.require_version('PangoCairo', '1.0')
    from gi.repository import Atk, Gdk, Gio, GLib, Gtk, GtkLayerShell as Layer, Pango, PangoCairo
except (ImportError, ValueError):  # pragma: no cover - headless stdlib unit env
    cairo = Atk = Gdk = Gio = GLib = Gtk = Layer = Pango = PangoCairo = None


# ---------------------------------------------------------------------------
# Constants (aligned with z16 Vulkan / 8-thread int8 Whisper & HIG tokens)
# ---------------------------------------------------------------------------

MODEL_CHOICES = dictation.MODEL_CHOICES
MODEL_KEYS = dictation.MODEL_KEYS
MODEL_LABELS = dictation.MODEL_LABELS
MODEL_CATALOG = dictation.MODEL_CATALOG

FASTER_WHISPER_CPU_THREADS = dictation.FASTER_WHISPER_CPU_THREADS
FASTER_WHISPER_COMPUTE_TYPE = dictation.FASTER_WHISPER_COMPUTE_TYPE
FASTER_WHISPER_VAD_FILTER = dictation.FASTER_WHISPER_VAD_FILTER
FASTER_WHISPER_NICE = dictation.FASTER_WHISPER_NICE

SAMPLE_RATE = dictation.SAMPLE_RATE
CHANNELS = dictation.CHANNELS
SAMPLE_WIDTH = dictation.SAMPLE_WIDTH

SOURCE_SYSTEM = 'system'
SOURCE_MICROPHONE = 'microphone'
SOURCE_CHOICES = (SOURCE_SYSTEM, SOURCE_MICROPHONE)
SOURCE_LABELS = {
    SOURCE_SYSTEM: 'System Audio',
    SOURCE_MICROPHONE: 'Mic',
}

FONT_SCALE_NORMAL = 'normal'
FONT_SCALE_LARGE = 'large'
FONT_SCALE_CHOICES = (FONT_SCALE_NORMAL, FONT_SCALE_LARGE)

MAX_TRANSCRIPT_LINES = 200
STRIP_VISIBLE_LINES = 2

STRIP_RADIUS = 12.0
STRIP_CANVAS_W = 664
STRIP_BODY_W = 640
STRIP_NORMAL_BODY_H = 98
STRIP_NORMAL_CANVAS_H = 118
STRIP_LARGE_BODY_H = 112
STRIP_LARGE_CANVAS_H = 132
STRIP_BOTTOM_MARGIN = 92
STRIP_ABOVE_DICTATION_MARGIN = 204
MINI_BAR_COUNT = 5

SOCKET_FILENAME = 'lumen-captions.sock'
TRIGGER_FILENAME = 'toggle-captions'
TEST_HOOK_FILENAME = 'lumen-captions-test.json'
PREF_FILENAME = 'lumenstep-captions.json'
CHUNK_DIR_NAME = 'lumen-captions'
SHORTCUT_LABEL = 'Super+Shift+C'
PRIVACY_LEASE_ID = 'live-captions-mic'

_MAX_SOCK_LINE = 8192
_TEST_ENVELOPE = (0.22, 0.48, 0.74, 0.88, 0.58, 0.34, 0.64, 0.82)
_MINI_WEIGHTS = (0.48, 0.80, 1.00, 0.78, 0.46)


# ---------------------------------------------------------------------------
# Environment, Motion & Path Helpers
# ---------------------------------------------------------------------------

def is_reduced_motion(env=None) -> bool:
    return dictation.is_reduced_motion(env)


def default_xdg_runtime_dir(env=None) -> Path:
    environ = os.environ if env is None else env
    return Path(environ.get('XDG_RUNTIME_DIR') or environ.get('LUMEN_RUN') or '/tmp')


def default_run_dir(env=None) -> Path:
    environ = os.environ if env is None else env
    return Path(environ.get('LUMEN_RUN') or environ.get('XDG_RUNTIME_DIR') or '/tmp')


def default_whisper_dir(env=None) -> Path:
    return dictation.default_whisper_dir(env)


def default_pref_path(env=None) -> Path:
    environ = os.environ if env is None else env
    cfg_home = (environ.get('XDG_CONFIG_HOME') or '').strip()
    if cfg_home:
        return Path(cfg_home) / PREF_FILENAME
    return Path.home() / '.config' / PREF_FILENAME


def default_drafts_dir(env=None) -> Path:
    environ = os.environ if env is None else env
    state_home = (environ.get('XDG_STATE_HOME') or '').strip()
    base = Path(state_home) if state_home else (Path.home() / '.local' / 'state')
    return base / 'lumenstep' / 'drafts'


def test_mode_enabled(env=None) -> bool:
    environ = os.environ if env is None else env
    return environ.get('LUMEN_CAPTIONS_TEST', '').strip() == '1'


def load_test_fixture(
    runtime_dir: Path | None = None,
    env=None,
    *,
    fallback_dir: Path | None = None,
) -> dict:
    environ = os.environ if env is None else env
    if not test_mode_enabled(environ):
        return {}
    candidates: list[Path] = []
    if runtime_dir is not None:
        candidates.append(Path(runtime_dir) / TEST_HOOK_FILENAME)
    xdg_rt = (environ.get('XDG_RUNTIME_DIR') or '').strip()
    if xdg_rt:
        p = Path(xdg_rt) / TEST_HOOK_FILENAME
        if p not in candidates:
            candidates.append(p)
    lumen_rt = (environ.get('LUMEN_RUN') or '').strip()
    if lumen_rt:
        p = Path(lumen_rt) / TEST_HOOK_FILENAME
        if p not in candidates:
            candidates.append(p)
    if fallback_dir is not None:
        p = Path(fallback_dir) / TEST_HOOK_FILENAME
        if p not in candidates:
            candidates.append(p)
    for path in candidates:
        if path.is_file():
            try:
                parsed = json.loads(path.read_text(encoding='utf-8'))
                if isinstance(parsed, dict):
                    return parsed
            except (OSError, ValueError):
                continue
    return {}


def _atomic_write_private(path: Path, data: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix='.lumen-cap-', dir=str(path.parent))
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, 'wb') as fh:
            fh.write(data)
            fh.flush()
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _sanitize_caption_text(raw: str) -> str:
    cleaned = dictation.clean_whisper_raw_output(raw)
    if not cleaned:
        return ''
    stripped = dictation._strip_control_chars(cleaned, allow_newline=True)
    lines = [' '.join(ln.split()) for ln in stripped.split('\n')]
    return '\n'.join(ln for ln in lines if ln).strip()


# ---------------------------------------------------------------------------
# Preferences (0600 atomic write; memory-only in Preview; enabled is transient)
# ---------------------------------------------------------------------------

@dataclass
class CaptionsConfig:
    enabled: bool = False  # Always session-transient; never persisted to disk
    source: str = SOURCE_SYSTEM
    font_scale: str = FONT_SCALE_NORMAL
    model: str = 'small.en'

    @classmethod
    def load(cls, path: Path | None, *, personal: bool = False) -> 'CaptionsConfig':
        if not personal or path is None or not path.is_file():
            return cls()
        try:
            raw = json.loads(path.read_text(encoding='utf-8'))
        except (OSError, ValueError):
            return cls()
        if not isinstance(raw, dict):
            return cls()
        source = raw.get('source') if raw.get('source') in SOURCE_CHOICES else SOURCE_SYSTEM
        raw_scale = raw.get('fontScale') or raw.get('font_scale')
        font_scale = raw_scale if raw_scale in FONT_SCALE_CHOICES else FONT_SCALE_NORMAL
        model = raw.get('model') if raw.get('model') in MODEL_KEYS else 'small.en'
        return cls(
            enabled=False,
            source=source,
            font_scale=font_scale,
            model=model,
        )

    def save(self, path: Path | None, *, personal: bool = False) -> None:
        if not personal or path is None:
            return
        payload = json.dumps({
            'source': self.source if self.source in SOURCE_CHOICES else SOURCE_SYSTEM,
            'fontScale': self.font_scale if self.font_scale in FONT_SCALE_CHOICES else FONT_SCALE_NORMAL,
            'model': self.model if self.model in MODEL_KEYS else 'small.en',
        }, indent=2).encode('utf-8') + b'\n'
        _atomic_write_private(path, payload, 0o600)


# ---------------------------------------------------------------------------
# Whisper Backend Resolution & Ephemeral 0700/0600 Audio Chunk Management
# ---------------------------------------------------------------------------

def resolve_whisper_backend(
    model: str = 'small.en',
    *,
    whisper_dir: Path | None = None,
    which_fn=shutil.which,
    find_spec_fn=importlib.util.find_spec,
    env=None,
    runtime_dir: Path | None = None,
) -> dict:
    """Discover local Vulkan whisper-cli / lumen-whisper-stream or CPU int8 faster-whisper backend."""
    environ = os.environ if env is None else env
    chosen = model if model in MODEL_KEYS else 'small.en'

    # Deterministic offline fixture mode runs instantaneously without live audio or downloads.
    if test_mode_enabled(environ):
        fixture = load_test_fixture(runtime_dir, environ)
        if fixture.get('simulateUnavailable'):
            return {
                'backend': 'unavailable',
                'label': 'Model required',
                'ready': False,
                'selected_ready': False,
                'model': chosen,
                'config': dictation.faster_whisper_config(chosen),
            }
        return {
            'backend': 'test',
            'label': str(fixture.get('engineLabel') or 'whisper.cpp (Vulkan)'),
            'ready': True,
            'selected_ready': True,
            'model': chosen,
            'config': dictation.faster_whisper_config(chosen),
        }

    return dictation.discover_backend(
        chosen,
        whisper_dir=whisper_dir,
        which_fn=which_fn,
        find_spec_fn=find_spec_fn,
        env=environ,
        runtime_dir=runtime_dir,
    )


def ensure_ephemeral_chunk_dir(xdg_runtime_dir: Path | None = None, *, env=None) -> Path:
    """Ensure $XDG_RUNTIME_DIR/lumen-captions/ exists with strict 0700 permissions."""
    base = Path(xdg_runtime_dir) if xdg_runtime_dir is not None else default_xdg_runtime_dir(env)
    chunk_dir = base / CHUNK_DIR_NAME
    chunk_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(chunk_dir, 0o700)
    return chunk_dir


def write_ephemeral_chunk(
    pcm_bytes: bytes,
    *,
    xdg_runtime_dir: Path | None = None,
    env=None,
) -> Path:
    """Write a private 0600 WAV chunk inside $XDG_RUNTIME_DIR/lumen-captions/ (0700)."""
    chunk_dir = ensure_ephemeral_chunk_dir(xdg_runtime_dir, env=env)
    usable = len(pcm_bytes) & ~1
    token = secrets.token_hex(12)
    chunk_path = chunk_dir / f'caption-{token}.wav'
    flags = os.O_CREAT | os.O_EXCL | os.O_RDWR
    fd = os.open(str(chunk_path), flags, 0o600)
    try:
        os.fchmod(fd, 0o600)
        header = dictation._build_wav_header(usable, SAMPLE_RATE, CHANNELS, SAMPLE_WIDTH)
        os.write(fd, header)
        if usable > 0:
            os.write(fd, pcm_bytes[:usable])
    except Exception:
        try:
            os.close(fd)
        except OSError:
            pass
        dictation.cleanup_wav(chunk_path)
        raise
    os.close(fd)
    return chunk_path


def wipe_ephemeral_chunks(xdg_runtime_dir: Path | None = None, *, chunk_dir: Path | None = None, env=None) -> int:
    """Immediately unlink all ephemeral audio chunk files in $XDG_RUNTIME_DIR/lumen-captions/."""
    target_dir = Path(chunk_dir) if chunk_dir is not None else (
        (Path(xdg_runtime_dir) if xdg_runtime_dir is not None else default_xdg_runtime_dir(env)) / CHUNK_DIR_NAME
    )
    removed = 0
    if not target_dir.exists():
        return 0
    try:
        for entry in list(target_dir.iterdir()):
            try:
                if entry.is_file() or entry.is_symlink():
                    entry.unlink(missing_ok=True)
                    removed += 1
            except OSError:
                pass
    except OSError:
        pass
    return removed


def transcribe_ephemeral_chunk(
    chunk_path: Path,
    backend_info: dict,
    *,
    runtime_dir: Path | None = None,
    env=None,
    run_fn=subprocess.run,
    fixture: dict | None = None,
) -> str:
    """Transcribe a private 0600 WAV chunk and ALWAYS unlink it immediately afterward."""
    try:
        dictation._verify_private_wav(chunk_path)
        kind = backend_info.get('backend')
        if kind == 'test':
            data = fixture if fixture is not None else load_test_fixture(runtime_dir, env)
            if data.get('simulateError'):
                raise RuntimeError(str(data.get('simulateError')))
            return _sanitize_caption_text(str(data.get('raw_text') or ''))
        raw = dictation.transcribe_wav(
            chunk_path,
            backend_info,
            runtime_dir=runtime_dir,
            env=env,
            run_fn=run_fn,
            fixture=fixture,
        )
        return _sanitize_caption_text(raw)
    finally:
        dictation.cleanup_wav(chunk_path)


# ---------------------------------------------------------------------------
# PulseAudio / PipeWire Active Output Monitor & Microphone Route Probing
# ---------------------------------------------------------------------------

def probe_default_sink_monitor(run_fn=media.command, which_fn=shutil.which) -> tuple[str, str, bool]:
    """Return (sink_id, monitor_source_device, available) for the active audio output."""
    if which_fn('pactl') is None:
        return ('', '@DEFAULT_MONITOR@', False)
    try:
        sink_id = str(run_fn('pactl', 'get-default-sink') or '').strip()
    except (OSError, subprocess.SubprocessError):
        return ('', '@DEFAULT_MONITOR@', False)
    if not sink_id or sink_id == '@DEFAULT_SINK@':
        return ('', '@DEFAULT_MONITOR@', False)
    if sink_id.endswith('.monitor'):
        base_sink = sink_id[:-len('.monitor')]
        return (base_sink, sink_id, True)
    return (sink_id, f'{sink_id}.monitor', True)


def probe_default_mic_source(run_fn=subprocess.check_output, which_fn=shutil.which) -> tuple[str, bool, bool]:
    """Return (source_id, muted, available) for the active microphone input."""
    if which_fn('pactl') is None:
        return ('', False, False)
    return dictation.probe_default_source(run_fn=run_fn)


class CaptionsAudioStream:
    """Streams 16 kHz mono s16le PCM from @DEFAULT_MONITOR@ / sink.monitor or microphone in memory."""

    def __init__(self, *, on_rms=None, which_fn=shutil.which, popen_fn=subprocess.Popen):
        self.on_rms = on_rms
        self._which_fn = which_fn
        self._popen_fn = popen_fn
        self._proc: subprocess.Popen | None = None
        self._reader: threading.Thread | None = None
        self._stop_event = threading.Event()
        self._lock = threading.Lock()
        self._pcm_buffer = bytearray()
        self._last_voice_at = 0.0
        self.device_name = ''
        self.source_mode = SOURCE_SYSTEM

    def start(self, *, source_mode: str, device_name: str) -> None:
        self.stop(wipe_buffer=False)
        if self._which_fn('parec') is None:
            raise RuntimeError('Audio capture tool (parec) is unavailable.')
        target_dev = device_name or ('@DEFAULT_MONITOR@' if source_mode == SOURCE_SYSTEM else '@DEFAULT_SOURCE@')
        stream_title = 'Live Captions (System Audio)' if source_mode == SOURCE_SYSTEM else 'Live Captions'
        cmd = [
            'parec',
            '--format=s16le',
            f'--rate={SAMPLE_RATE}',
            f'--channels={CHANNELS}',
            '--latency-msec=40',
            '--client-name=Live Captions',
            f'--stream-name={stream_title}',
            '--property=application.id=org.lumenstep.captions',
            '--property=application.name=Live Captions',
            f'--device={target_dev}',
        ]
        proc = self._popen_fn(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            bufsize=0,
        )
        self._proc = proc
        self.device_name = target_dev
        self.source_mode = source_mode
        self._stop_event.clear()
        with self._lock:
            self._last_voice_at = time.monotonic()
        self._reader = threading.Thread(target=self._read_loop, args=(proc,), daemon=True)
        self._reader.start()

    def _read_loop(self, proc: subprocess.Popen) -> None:
        stream = proc.stdout
        if stream is None:
            return
        max_bytes = 24 * SAMPLE_RATE * SAMPLE_WIDTH
        try:
            while not self._stop_event.is_set():
                chunk = stream.read(1280)  # 40 ms @ 16 kHz mono s16le
                if not chunk:
                    break
                rms = dictation.pcm16_rms(chunk)
                now = time.monotonic()
                with self._lock:
                    self._pcm_buffer.extend(chunk)
                    if len(self._pcm_buffer) > max_bytes:
                        del self._pcm_buffer[:-max_bytes]
                    if rms >= 0.030:
                        self._last_voice_at = now
                if callable(self.on_rms):
                    self.on_rms(rms)
        finally:
            try:
                stream.close()
            except OSError:
                pass

    def snapshot_pcm(self) -> tuple[bytes, float, float]:
        now = time.monotonic()
        with self._lock:
            data = bytes(self._pcm_buffer)
            silence = max(0.0, now - self._last_voice_at) if self._last_voice_at > 0 else 0.0
        return data, silence, now

    def consume_pcm(self, n_bytes: int, snapshot_mono: float = 0.0) -> None:
        with self._lock:
            if snapshot_mono > 0.0 and self._last_voice_at <= snapshot_mono:
                self._pcm_buffer.clear()
                self._last_voice_at = time.monotonic()
            else:
                drop = max(0, min(int(n_bytes), len(self._pcm_buffer)))
                if drop > 0:
                    del self._pcm_buffer[:drop]
                if not self._pcm_buffer:
                    self._last_voice_at = time.monotonic()

    def clear_buffer(self) -> None:
        with self._lock:
            for idx in range(len(self._pcm_buffer)):
                self._pcm_buffer[idx] = 0
            self._pcm_buffer.clear()
            self._last_voice_at = 0.0

    def buffer_size(self) -> int:
        with self._lock:
            return len(self._pcm_buffer)

    def is_running(self) -> bool:
        return self._proc is not None and self._proc.poll() is None

    def stop(self, *, wipe_buffer: bool = True) -> None:
        self._stop_event.set()
        proc = self._proc
        self._proc = None
        if proc is not None:
            if proc.poll() is None:
                try:
                    proc.terminate()
                    proc.wait(timeout=1.0)
                except (OSError, subprocess.SubprocessError):
                    try:
                        proc.kill()
                        proc.wait(timeout=0.8)
                    except (OSError, subprocess.SubprocessError):
                        pass
        reader = self._reader
        self._reader = None
        if reader is not None and reader is not threading.current_thread():
            reader.join(timeout=0.8)
        if wipe_buffer:
            self.clear_buffer()


# ---------------------------------------------------------------------------
# Clipboard, Scratch Drafts, Socket Auth & Caption Wrapping Helpers
# ---------------------------------------------------------------------------

def verify_peer_uid(conn: socket.socket, *, expected_uid: int | None = None) -> bool:
    """Verify AF_UNIX peer credentials match the current user UID via SO_PEERCRED."""
    want_uid = os.getuid() if expected_uid is None else int(expected_uid)
    try:
        raw_cred = conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize('3i'))
        _pid, peer_uid, _gid = struct.unpack('3i', raw_cred)
        return int(peer_uid) == want_uid
    except (OSError, struct.error):
        return False


def copy_transcript_to_clipboard(
    text: str,
    *,
    which_fn=shutil.which,
    run_fn=subprocess.run,
    env=None,
) -> bool:
    """Copy transcript UTF-8 text to Wayland clipboard via stdin without touching disk."""
    content = (text or '').strip()
    if not content:
        return False
    environ = os.environ if env is None else env
    custom_runner = (run_fn is not subprocess.run) or (which_fn is not shutil.which)
    if test_mode_enabled(environ) and not custom_runner:
        return True
    wl_copy = which_fn('wl-copy')
    if not wl_copy and which_fn is shutil.which and os.access('/usr/bin/wl-copy', os.X_OK):
        wl_copy = '/usr/bin/wl-copy'
    if not wl_copy:
        return False
    try:
        proc = run_fn(
            [str(wl_copy), '--type', 'text/plain;charset=utf-8'],
            input=content.encode('utf-8'),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=5.0,
            check=False,
        )
        return getattr(proc, 'returncode', 0) == 0
    except (OSError, subprocess.SubprocessError):
        return False


def write_transcript_draft(
    lines: list[str] | tuple[str, ...],
    *,
    drafts_dir: Path | None = None,
    env=None,
    now: datetime | None = None,
) -> Path | None:
    """Write a private 0600 scratch draft in $XDG_STATE_HOME/lumenstep/drafts/captions-<stamp>.md."""
    cleaned = [str(ln).strip() for ln in (lines or ()) if str(ln).strip()]
    if not cleaned:
        return None
    folder = Path(drafts_dir) if drafts_dir is not None else default_drafts_dir(env)
    folder.mkdir(parents=True, exist_ok=True)
    os.chmod(folder, 0o700)
    ts = now if now is not None else datetime.now()
    stamp = ts.strftime('%Y%m%d-%H%M%S')
    candidate = folder / f'captions-{stamp}.md'
    suffix = 2
    while candidate.exists():
        candidate = folder / f'captions-{stamp}-{suffix}.md'
        suffix += 1
    header = f'# Live Captions ({ts.strftime("%Y-%m-%d %H:%M")})\n\n'
    body = '\n'.join(cleaned) + '\n'
    _atomic_write_private(candidate, (header + body).encode('utf-8'), 0o600)
    return candidate


def format_visible_caption_lines(
    transcript_lines: list[str] | tuple[str, ...],
    partial_line: str = '',
    *,
    font_scale: str = FONT_SCALE_NORMAL,
    max_lines: int = STRIP_VISIBLE_LINES,
) -> list[str]:
    """Wrap recent caption sentences and return the trailing `max_lines` crisp display lines."""
    width_chars = 56 if font_scale == FONT_SCALE_LARGE else 72
    combined: list[str] = [str(ln).strip() for ln in (transcript_lines or ()) if str(ln).strip()]
    partial = str(partial_line or '').strip()
    if partial and (not combined or combined[-1] != partial):
        combined.append(partial)
    if not combined:
        return []
    # Wrap only the recent tail needed to fill 2 lines cleanly.
    tail = combined[-6:]
    wrapped: list[str] = []
    for entry in tail:
        chunks = textwrap.wrap(
            entry,
            width=width_chars,
            break_long_words=True,
            break_on_hyphens=True,
        )
        if chunks:
            wrapped.extend(chunks)
    return wrapped[-max_lines:]


def update_mini_bars(
    prev_bars: list[float] | tuple[float, ...],
    rms: float,
    *,
    reduced_motion: bool = False,
    phase: float = 0.0,
) -> list[float]:
    level = max(0.0, min(1.0, float(rms)))
    if reduced_motion:
        return [
            round(max(0.16, min(1.0, 0.16 + level * weight * 0.84)), 3)
            for weight in _MINI_WEIGHTS
        ]
    prev = list(prev_bars) if len(prev_bars) == MINI_BAR_COUNT else [0.16] * MINI_BAR_COUNT
    out = []
    for idx, weight in enumerate(_MINI_WEIGHTS):
        ripple = 0.80 + 0.20 * math.sin(phase * 4.2 + idx * 1.05)
        target = max(0.16, min(1.0, 0.16 + level * weight * ripple * 0.88))
        alpha = 0.62 if target >= prev[idx] else 0.32
        out.append(round(prev[idx] + (target - prev[idx]) * alpha, 3))
    return out


# ---------------------------------------------------------------------------
# Strip Geometry & Palette Helpers
# ---------------------------------------------------------------------------

def strip_dimensions(font_scale: str) -> tuple[int, int, int, int]:
    """Return (canvas_w, canvas_h, body_w, body_h) for the requested fontScale."""
    if font_scale == FONT_SCALE_LARGE:
        return (STRIP_CANVAS_W, STRIP_LARGE_CANVAS_H, STRIP_BODY_W, STRIP_LARGE_BODY_H)
    return (STRIP_CANVAS_W, STRIP_NORMAL_CANVAS_H, STRIP_BODY_W, STRIP_NORMAL_BODY_H)


def strip_button_rects(
    canvas_w: float,
    body_w: float,
    source: str,
) -> dict[str, tuple[float, float, float, float]]:
    """Compute exact logical button hit rectangles inside the caption strip header."""
    px = round((canvas_w - body_w) * 0.5)
    py = 8.0
    btn_y = py + 8.0
    btn_h = 26.0
    gap = 6.0

    close_w = 28.0
    editor_w = 58.0
    copy_w = 56.0
    scale_w = 38.0
    source_w = 104.0 if source == SOURCE_SYSTEM else 62.0

    close_x = px + body_w - 10.0 - close_w
    # Anti-slip 10-unit gap before Close button, matching LumenStep window-control safety principle.
    editor_x = close_x - 10.0 - editor_w
    copy_x = editor_x - gap - copy_w
    scale_x = copy_x - gap - scale_w
    source_x = scale_x - gap - source_w

    return {
        'source': (source_x, btn_y, source_w, btn_h),
        'fontScale': (scale_x, btn_y, scale_w, btn_h),
        'copy': (copy_x, btn_y, copy_w, btn_h),
        'editor': (editor_x, btn_y, editor_w, btn_h),
        'close': (close_x, btn_y, close_w, btn_h),
    }


def _srgb_channel_lum(c: int) -> float:
    v = max(0, min(255, int(c))) / 255.0
    return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4


def relative_luminance(rgb: tuple[int, int, int]) -> float:
    r, g, b = rgb[:3]
    return 0.2126 * _srgb_channel_lum(r) + 0.7152 * _srgb_channel_lum(g) + 0.0722 * _srgb_channel_lum(b)


def contrast_ratio(a: tuple[int, int, int], b: tuple[int, int, int]) -> float:
    la = relative_luminance(a)
    lb = relative_luminance(b)
    hi, lo = (la, lb) if la >= lb else (lb, la)
    return (hi + 0.05) / (lo + 0.05)


def _ensure_wcag_aa(
    fg: tuple[int, int, int],
    bg: tuple[int, int, int],
    minimum: float = 4.5,
) -> tuple[int, int, int]:
    if _appearance_mod is not None:
        return _appearance_mod.ensure_contrast(fg, bg, minimum)
    if contrast_ratio(fg, bg) >= minimum:
        return fg
    target = (0, 0, 0) if relative_luminance(bg) >= 0.18 else (255, 255, 255)
    for step in range(1, 101):
        frac = step / 100.0
        cand = tuple(int(round(fg[i] * (1.0 - frac) + target[i] * frac)) for i in range(3))
        if contrast_ratio(cand, bg) >= minimum:
            return cand
    opp = (255, 255, 255) if target == (0, 0, 0) else (0, 0, 0)
    return opp if contrast_ratio(opp, bg) > contrast_ratio(target, bg) else target


def _rounded_rect(ctx, x: float, y: float, w: float, h: float, r: float) -> None:
    r = max(0.0, min(r, w * 0.5, h * 0.5))
    ctx.new_sub_path()
    ctx.arc(x + w - r, y + r, r, -math.pi * 0.5, 0.0)
    ctx.arc(x + w - r, y + h - r, r, 0.0, math.pi * 0.5)
    ctx.arc(x + r, y + h - r, r, math.pi * 0.5, math.pi)
    ctx.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    ctx.close_path()


# ---------------------------------------------------------------------------
# CaptionsController (Core Service + GTK Strip + AppKit captionsBar Bridge)
# ---------------------------------------------------------------------------

class CaptionsController:
    """Orchestrates system-wide On-Device Live Captions across GTK and AppKit shells."""

    _is_captions_controller = True

    def __init__(
        self,
        desktop,
        surface_factory=None,
        *,
        out_dir: Path | None = None,
        runtime_dir: Path | None = None,
        xdg_runtime_dir: Path | None = None,
        pref_path: Path | None = None,
        whisper_dir: Path | None = None,
        drafts_dir: Path | None = None,
        personal: bool = False,
        on_change=None,
        editor_opener=None,
        clipboard_fn=None,
        sink_prober=probe_default_sink_monitor,
        mic_prober=probe_default_mic_source,
        stream_factory=None,
        enable_watchers: bool = True,
    ):
        self.desktop = desktop
        self.surface_factory = surface_factory
        self.run_dir = Path(runtime_dir) if runtime_dir is not None else default_run_dir()
        if xdg_runtime_dir is not None:
            self.xdg_runtime_dir = Path(xdg_runtime_dir)
        elif runtime_dir is not None:
            self.xdg_runtime_dir = Path(runtime_dir)
        else:
            self.xdg_runtime_dir = default_xdg_runtime_dir()
        self.out_dir = Path(out_dir) if out_dir is not None else Path(os.getenv('LUMEN_OUT', str(self.run_dir)))
        self.pref_path = Path(pref_path) if pref_path is not None else default_pref_path()
        self.whisper_dir = Path(whisper_dir) if whisper_dir is not None else default_whisper_dir()
        self.drafts_dir = Path(drafts_dir) if drafts_dir is not None else default_drafts_dir()
        self.personal = bool(personal)
        self.on_change = on_change
        self.editor_opener = editor_opener
        self._clipboard_fn = clipboard_fn
        self._sink_prober = sink_prober
        self._mic_prober = mic_prober

        self.config = CaptionsConfig.load(self.pref_path, personal=self.personal)
        self.chunk_dir = self.xdg_runtime_dir / CHUNK_DIR_NAME
        wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
        self.audio_stream = (
            stream_factory(on_rms=self._on_audio_rms)
            if callable(stream_factory)
            else CaptionsAudioStream(on_rms=self._on_audio_rms)
        )
        self.stream_worker = dictation.WhisperStreamWorker()
        self._pool = ThreadPoolExecutor(max_workers=1)

        # Runtime state (enabled is session-transient)
        self.enabled = False
        self.state = 'idle'  # 'idle' | 'listening' | 'muted' | 'unavailable'
        self.transcript_lines: list[str] = []
        self.partial_line = ''
        self.last_copied_text = ''
        self.last_draft_path: Path | None = None
        self._copied_until = 0.0
        self.last_rms = 0.0
        self.bars = [0.16] * MINI_BAR_COUNT
        self._phase = 0.0
        self._envelope_step = 0
        self._bound_sink = ''
        self._bound_source = ''
        self._bound_device = ''
        self.rebind_count = 0
        self._mic_muted = False
        self._privacy_leased = False
        self._decode_busy = False
        self._last_decode_at = 0.0
        self._last_decoded_bytes = 0
        self._last_route_probe_at = 0.0
        self._test_step_idx = 0
        self._session_seq = 0
        self._last_error = ''
        self._last_note = ''
        self._stopped = False
        self._last_bottom_margin = STRIP_BOTTOM_MARGIN

        # Triggers, lock marker & control socket
        self.socket_path = self.xdg_runtime_dir / SOCKET_FILENAME
        self.trigger_path = self.run_dir / TRIGGER_FILENAME
        self.out_trigger_path = self.out_dir / TRIGGER_FILENAME
        self.lock_path = self.run_dir / 'locked'
        self._server_sock: socket.socket | None = None
        self._server_watch = 0
        self._trigger_monitor = None
        self._out_trigger_monitor = None
        self._lock_monitor = None
        self._poll_timer = 0
        self._tick_timer = 0

        # GTK Layer-Shell OVERLAY strip state
        self.window = None
        self.area = None
        self._hover_btn = ''
        self._pressed_btn = ''
        self._gtk_output_monitor = None

        # AppKit captionsBar bridge state
        self.native_output: str | None = None
        self.native_serial = 0

        if enable_watchers and GLib is not None:
            self._start_watchers()
            self._start_socket()

    # --- Backend & Media Controls Snapshot ---

    def _backend_info(self) -> dict:
        return resolve_whisper_backend(
            self.config.model,
            whisper_dir=self.whisper_dir,
            runtime_dir=self.xdg_runtime_dir,
        )

    def media_control_state(self) -> dict:
        src_label = SOURCE_LABELS.get(self.config.source, 'System Audio')
        if self.enabled:
            subtitle = f'On · {src_label}'
        else:
            subtitle = f'Off · {SHORTCUT_LABEL}'
        return {
            'enabled': bool(self.enabled),
            'state': self.state,
            'source': self.config.source,
            'sourceLabel': src_label,
            'fontScale': self.config.font_scale,
            'shortcut': SHORTCUT_LABEL,
            'subtitle': subtitle,
        }

    def snapshot(self) -> dict:
        backend = self._backend_info()
        return {
            'enabled': bool(self.enabled),
            'state': self.state,
            'source': self.config.source,
            'sourceLabel': SOURCE_LABELS.get(self.config.source, 'System Audio'),
            'fontScale': self.config.font_scale,
            'model': self.config.model,
            'shortcut': SHORTCUT_LABEL,
            'engineKind': backend['backend'],
            'engineLabel': backend['label'],
            'modelReady': bool(backend['ready']),
            'lineCount': len(self.transcript_lines),
            'hasTranscript': self.has_transcript(),
            'boundDevice': self._bound_device,
            'rebindCount': self.rebind_count,
            'muted': bool(self._mic_muted and self.config.source == SOURCE_MICROPHONE),
            'error': self._last_error,
            'note': self._last_note,
        }

    def _emit_change(self) -> None:
        if callable(self.on_change):
            self.on_change()
        settings = getattr(self.desktop, 'settings', None)
        pub_media = getattr(settings, 'publish_media', None)
        if callable(pub_media):
            try:
                pub_media()
            except Exception:
                pass

    # --- Preferences Mutators ---

    def set_source(self, source: str) -> bool:
        if source not in SOURCE_CHOICES:
            raise ValueError(f'Invalid Live Captions source: {source!r}')
        if source == self.config.source:
            return True
        self.config.source = source
        self.config.save(self.pref_path, personal=self.personal)
        self._last_error = ''
        if self.enabled:
            self._rebind_active_capture(force=True)
            self._refresh_strip()
        self._emit_change()
        return True

    def toggle_source(self) -> str:
        nxt = SOURCE_MICROPHONE if self.config.source == SOURCE_SYSTEM else SOURCE_SYSTEM
        self.set_source(nxt)
        return self.config.source

    def set_font_scale(self, font_scale: str) -> bool:
        if font_scale not in FONT_SCALE_CHOICES:
            raise ValueError(f'Invalid Live Captions fontScale: {font_scale!r}')
        if font_scale == self.config.font_scale:
            return True
        self.config.font_scale = font_scale
        self.config.save(self.pref_path, personal=self.personal)
        if self.enabled:
            self._resize_and_refresh_strip()
        self._emit_change()
        return True

    def toggle_font_scale(self) -> str:
        nxt = FONT_SCALE_LARGE if self.config.font_scale == FONT_SCALE_NORMAL else FONT_SCALE_NORMAL
        self.set_font_scale(nxt)
        return self.config.font_scale

    def set_model(self, model_or_index) -> None:
        if isinstance(model_or_index, int) and not isinstance(model_or_index, bool):
            if not 0 <= model_or_index < len(MODEL_KEYS):
                raise ValueError('Invalid captions model index')
            chosen = MODEL_KEYS[model_or_index]
        elif isinstance(model_or_index, str) and model_or_index in MODEL_KEYS:
            chosen = model_or_index
        else:
            raise ValueError('Invalid captions model')
        self.config.model = chosen
        self.config.save(self.pref_path, personal=self.personal)
        self._last_error = ''
        self._emit_change()

    # --- Privacy Lease & Lock Screen Enforcement ---

    def is_locked(self) -> bool:
        return self.lock_path.exists()

    def _sync_privacy_lease(self) -> None:
        want_lease = bool(
            self.enabled
            and not self._stopped
            and not self.is_locked()
            and self.config.source == SOURCE_MICROPHONE
            and self.state == 'listening'
        )
        privacy = getattr(self.desktop, 'privacy', None)
        if want_lease and not self._privacy_leased:
            if privacy is not None and hasattr(privacy, 'acquire_lease'):
                privacy.acquire_lease(
                    PRIVACY_LEASE_ID,
                    capability='mic',
                    app_id='org.lumenstep.captions',
                    app_name='Live Captions',
                )
            self._privacy_leased = True
        elif not want_lease and self._privacy_leased:
            self._privacy_leased = False
            if privacy is not None and hasattr(privacy, 'release_lease'):
                privacy.release_lease(PRIVACY_LEASE_ID)

    # --- Rolling Session Transcript, Copy & Open in Editor ---

    def has_transcript(self) -> bool:
        return bool(self.transcript_lines or self.partial_line.strip())

    def transcript_entries(self) -> list[str]:
        entries = list(self.transcript_lines)
        partial = self.partial_line.strip()
        if partial and (not entries or entries[-1] != partial):
            entries.append(partial)
        return entries[-MAX_TRANSCRIPT_LINES:]

    def transcript_text(self) -> str:
        return '\n'.join(self.transcript_entries())

    def clear_transcript(self) -> None:
        self.transcript_lines.clear()
        self.partial_line = ''
        if self.enabled:
            self._refresh_strip()

    def ingest_caption(self, text: str, *, partial: bool = False) -> bool:
        """Append or update live caption text inside the bounded 200-line rolling transcript."""
        cleaned = _sanitize_caption_text(text)
        if not cleaned:
            if not partial and self.partial_line:
                self._commit_line(self.partial_line)
                self.partial_line = ''
                if self.enabled:
                    self._refresh_strip()
            return False
        parts = [ln.strip() for ln in cleaned.split('\n') if ln.strip()]
        if not parts:
            return False
        if partial:
            for finalized in parts[:-1]:
                self._commit_line(finalized)
            self.partial_line = parts[-1]
        else:
            self.partial_line = ''
            for line in parts:
                self._commit_line(line)
        if self.enabled:
            self._refresh_strip()
        return True

    def _commit_line(self, line: str) -> None:
        clean = ' '.join(str(line).split()).strip()
        if not clean:
            return
        if self.transcript_lines and self.transcript_lines[-1] == clean:
            return
        self.transcript_lines.append(clean)
        if len(self.transcript_lines) > MAX_TRANSCRIPT_LINES:
            del self.transcript_lines[:-MAX_TRANSCRIPT_LINES]

    def copy_transcript(self) -> bool:
        text = self.transcript_text()
        if not text.strip():
            return False
        if callable(self._clipboard_fn):
            ok = bool(self._clipboard_fn(text))
        else:
            ok = copy_transcript_to_clipboard(text)
        if ok:
            self.last_copied_text = text
            self._copied_until = time.monotonic() + 1.5
            if self.enabled:
                self._refresh_strip()
        return ok

    def open_in_editor(self) -> Path | None:
        if self.is_locked():
            return None
        entries = self.transcript_entries()
        if not entries:
            return None
        draft = write_transcript_draft(entries, drafts_dir=self.drafts_dir)
        if draft is None:
            return None
        self.last_draft_path = draft
        self._launch_editor_for_draft(draft)
        return draft

    def _launch_editor_for_draft(self, draft_path: Path) -> None:
        if callable(self.editor_opener):
            self.editor_opener(draft_path)
            return
        open_fn = getattr(self.desktop, 'open', None)
        if callable(open_fn):
            try:
                open_fn('Editor', args=[str(draft_path)])
                return
            except Exception:
                pass
        if test_mode_enabled():
            return
        for candidate in (
            Path('/usr/lib/lumenstep/opt/LumenEditor.app/LumenEditor'),
            Path('/opt/LumenEditor.app/LumenEditor'),
        ):
            if candidate.is_file() and os.access(candidate, os.X_OK):
                try:
                    subprocess.Popen(
                        [str(candidate), str(draft_path)],
                        stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                    return
                except OSError:
                    pass
        lumen_cli = shutil.which('lumen')
        if lumen_cli:
            try:
                subprocess.Popen(
                    [lumen_cli, 'open', str(draft_path)],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except OSError:
                pass

    # --- Lifecycle: Start, Stop, Toggle, Route Rebinding & Decode ---

    def toggle(self) -> bool:
        if self.enabled:
            self.stop(reason='toggled')
            return False
        return self.start()

    def start(self) -> bool:
        if self._stopped or self.is_locked():
            return False
        if self.enabled:
            return True
        self._session_seq += 1
        self._last_error = ''
        self._last_note = ''
        self.last_rms = 0.0
        self._phase = 0.0
        self._envelope_step = 0
        self._test_step_idx = 0
        self._decode_busy = False
        self._last_decode_at = 0.0
        self._last_decoded_bytes = 0
        self.bars = [0.16] * MINI_BAR_COUNT
        ensure_ephemeral_chunk_dir(self.xdg_runtime_dir)

        backend = self._backend_info()
        self.enabled = True
        self.config.enabled = True

        if not backend['ready']:
            self.state = 'unavailable'
            self._bound_device = ''
            self._sync_privacy_lease()
            self._show_strip()
            self._start_tick()
            self._emit_change()
            return True

        if not self._bind_capture_stream(initial=True):
            self.enabled = False
            self.config.enabled = False
            self.state = 'idle'
            wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
            self._sync_privacy_lease()
            self._emit_change()
            return False

        if backend.get('backend') == 'test':
            fixture = load_test_fixture(self.xdg_runtime_dir, fallback_dir=self.run_dir)
            initial_lines = fixture.get('initial_lines')
            if isinstance(initial_lines, list):
                for ln in initial_lines:
                    if isinstance(ln, str) and ln.strip():
                        self.ingest_caption(ln, partial=False)
            partial = str(fixture.get('partial_text') or '').strip()
            if partial:
                self.ingest_caption(partial, partial=True)
        elif backend.get('backend') == 'whisper_vulkan' and backend.get('stream_binary'):
            self._pool.submit(self.stream_worker.ensure_warm, backend)

        self._sync_privacy_lease()
        self._show_strip()
        self._start_tick()
        self._emit_change()
        return True

    def _bind_capture_stream(self, *, initial: bool = False) -> bool:
        fixture = load_test_fixture(self.xdg_runtime_dir, fallback_dir=self.run_dir)
        is_test = test_mode_enabled()

        if self.config.source == SOURCE_SYSTEM:
            self._mic_muted = False
            sink_id, monitor_dev, _avail = self._sink_prober()
            if is_test and fixture.get('default_sink'):
                sink_id = str(fixture['default_sink']).strip()
                monitor_dev = f'{sink_id}.monitor'
            target_dev = monitor_dev or '@DEFAULT_MONITOR@'
            changed = (not initial) and (target_dev != self._bound_device)
            if not is_test:
                try:
                    self.audio_stream.start(source_mode=SOURCE_SYSTEM, device_name=target_dev)
                except Exception:
                    self._last_error = 'Could not monitor system audio output.'
                    return False
            else:
                self.audio_stream.stop(wipe_buffer=True)
                self.audio_stream.device_name = target_dev
                self.audio_stream.source_mode = SOURCE_SYSTEM
            self._bound_sink = sink_id
            self._bound_source = ''
            self._bound_device = target_dev
            self.state = 'listening'
            if changed:
                self.rebind_count += 1
            return True

        # Microphone source
        mic_id, muted, _avail = self._mic_prober()
        if is_test:
            if fixture.get('default_source'):
                mic_id = str(fixture['default_source']).strip()
            if 'simulate_muted' in fixture:
                muted = bool(fixture['simulate_muted'])
        self._mic_muted = bool(muted)
        target_dev = mic_id or '@DEFAULT_SOURCE@'
        changed = (not initial) and (target_dev != self._bound_device)
        if self._mic_muted:
            self.audio_stream.stop(wipe_buffer=True)
            self._bound_source = mic_id
            self._bound_sink = ''
            self._bound_device = target_dev
            self.state = 'muted'
            return True

        if not is_test:
            try:
                self.audio_stream.start(source_mode=SOURCE_MICROPHONE, device_name=target_dev)
            except Exception:
                self._last_error = 'Could not open microphone stream.'
                return False
        else:
            self.audio_stream.stop(wipe_buffer=True)
            self.audio_stream.device_name = target_dev
            self.audio_stream.source_mode = SOURCE_MICROPHONE
        self._bound_source = mic_id
        self._bound_sink = ''
        self._bound_device = target_dev
        self.state = 'listening'
        if changed:
            self.rebind_count += 1
        return True

    def _rebind_active_capture(self, *, force: bool = False) -> bool:
        if not self.enabled or self._stopped:
            return False
        if self.is_locked():
            self.stop(reason='locked')
            return False
        backend = self._backend_info()
        if not backend['ready']:
            self.audio_stream.stop(wipe_buffer=True)
            self.state = 'unavailable'
            self._sync_privacy_lease()
            return False
        if force:
            self.audio_stream.stop(wipe_buffer=True)
            wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
            self._bound_device = ''
        ok = self._bind_capture_stream(initial=force)
        if not ok:
            self.stop(reason='error')
            return False
        self._sync_privacy_lease()
        return True

    def check_audio_route(self) -> bool:
        """Probe active PulseAudio/PipeWire default route and rebind monitor/mic if changed."""
        if not self.enabled or self._stopped or self.state == 'unavailable':
            return False
        fixture = load_test_fixture(self.xdg_runtime_dir, fallback_dir=self.run_dir)
        is_test = test_mode_enabled()

        if self.config.source == SOURCE_SYSTEM:
            sink_id, monitor_dev, _ = self._sink_prober()
            if is_test and fixture.get('default_sink'):
                sink_id = str(fixture['default_sink']).strip()
                monitor_dev = f'{sink_id}.monitor'
            target_dev = monitor_dev or '@DEFAULT_MONITOR@'
            if (sink_id and sink_id != self._bound_sink) or (target_dev != self._bound_device):
                self._bind_capture_stream(initial=False)
                self._sync_privacy_lease()
                self._refresh_strip()
                return True
            return False

        mic_id, muted, _ = self._mic_prober()
        if is_test:
            if fixture.get('default_source'):
                mic_id = str(fixture['default_source']).strip()
            if 'simulate_muted' in fixture:
                muted = bool(fixture['simulate_muted'])
        target_dev = mic_id or '@DEFAULT_SOURCE@'
        if bool(muted) != self._mic_muted or (mic_id and mic_id != self._bound_source) or (target_dev != self._bound_device):
            self._bind_capture_stream(initial=False)
            self._sync_privacy_lease()
            self._refresh_strip()
            return True
        return False

    def notify_default_routes(
        self,
        *,
        sink_id: str = '',
        source_id: str = '',
        source_muted: bool = False,
    ) -> bool:
        """Fast-path route notification from Settings' background PulseAudio poller."""
        if not self.enabled or self._stopped or self.state == 'unavailable':
            return False
        if self.config.source == SOURCE_SYSTEM and sink_id and sink_id != self._bound_sink:
            return self.check_audio_route()
        if self.config.source == SOURCE_MICROPHONE:
            if (source_id and source_id != self._bound_source) or (bool(source_muted) != self._mic_muted):
                return self.check_audio_route()
        return False

    def stop(self, *, reason: str = 'stopped') -> None:
        self._session_seq += 1
        self._stop_tick()
        self.enabled = False
        self.config.enabled = False
        self.state = 'idle'
        self._decode_busy = False
        self._last_decoded_bytes = 0
        self.last_rms = 0.0
        self.bars = [0.16] * MINI_BAR_COUNT
        self.audio_stream.stop(wipe_buffer=True)
        wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
        if self.partial_line.strip() and reason not in ('locked', 'error'):
            self._commit_line(self.partial_line)
        self.partial_line = ''
        if reason == 'error' and not self._last_error:
            self._last_error = 'Live Captions stopped due to an audio error.'
        self._sync_privacy_lease()
        self._hide_strip()
        self._emit_change()

    def _on_audio_rms(self, rms: float) -> None:
        if self.enabled and self.state == 'listening':
            self.last_rms = max(self.last_rms * 0.45, float(rms))

    def _maybe_schedule_decode(self) -> None:
        if self._decode_busy or not self.enabled or self.state != 'listening':
            return
        now = time.monotonic()
        if now - self._last_decode_at < 0.35:
            return
        backend = self._backend_info()
        session_seq = self._session_seq

        if backend.get('backend') == 'test':
            fixture = load_test_fixture(self.xdg_runtime_dir, fallback_dir=self.run_dir)
            steps = fixture.get('stream_steps')
            if not isinstance(steps, list) or self._test_step_idx >= len(steps):
                return
            item = steps[self._test_step_idx]
            self._test_step_idx += 1
            self._last_decode_at = now
            if isinstance(item, dict):
                txt = str(item.get('text') or '')
                is_partial = bool(item.get('partial', False))
            else:
                txt = str(item or '')
                is_partial = False
            self.ingest_caption(txt, partial=is_partial)
            return

        pcm, silence_sec, snapshot_mono = self.audio_stream.snapshot_pcm()
        min_bytes = int(SAMPLE_RATE * SAMPLE_WIDTH * 0.50)
        if len(pcm) < min_bytes:
            return
        should_seal = (
            (silence_sec >= 0.95 and len(pcm) >= int(SAMPLE_RATE * SAMPLE_WIDTH * 0.80))
            or (len(pcm) >= int(SAMPLE_RATE * SAMPLE_WIDTH * 9.0))
        )
        if not should_seal and len(pcm) == self._last_decoded_bytes:
            return

        # For CPU faster-whisper (no streaming pipe), decode on sealed chunks to protect laptop thermals.
        if backend.get('backend') == 'faster_whisper' and not should_seal:
            return

        self._decode_busy = True
        self._last_decode_at = now
        decoded_len = len(pcm)

        def decode_job():
            if backend.get('backend') == 'whisper_vulkan' and backend.get('stream_binary'):
                stream_txt = self.stream_worker.decode_pcm(pcm, backend, final=should_seal)
                if stream_txt is not None:
                    return _sanitize_caption_text(stream_txt)
            chunk_path = write_ephemeral_chunk(pcm, xdg_runtime_dir=self.xdg_runtime_dir)
            return transcribe_ephemeral_chunk(
                chunk_path,
                backend,
                runtime_dir=self.xdg_runtime_dir,
            )

        def decode_done(fut):
            self._decode_busy = False
            if self._stopped or not self.enabled or session_seq != self._session_seq or self.is_locked():
                wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
                return False
            try:
                text = fut.result()
            except Exception:
                return False
            self._last_decoded_bytes = decoded_len
            if text:
                self.ingest_caption(text, partial=not should_seal)
            if should_seal:
                if not text and self.partial_line:
                    self._commit_line(self.partial_line)
                    self.partial_line = ''
                self.audio_stream.consume_pcm(decoded_len, snapshot_mono)
                self._last_decoded_bytes = 0
                self._refresh_strip()
            return False

        fut = self._pool.submit(decode_job)
        if GLib is not None:
            fut.add_done_callback(lambda f: GLib.idle_add(decode_done, f))
        else:
            decode_done(fut)

    # --- Watchers, Health & UNIX Control Socket ---

    def _consume_triggers(self) -> bool:
        triggered = False
        for path in (self.trigger_path, self.out_trigger_path):
            if path.exists():
                triggered = True
                try:
                    path.unlink(missing_ok=True)
                except OSError:
                    pass
        if triggered:
            self.toggle()
        return triggered

    def check_health(self) -> None:
        if self._stopped:
            return
        if self.is_locked():
            if self.enabled or self.audio_stream.buffer_size() > 0 or self.chunk_dir.exists():
                if self.enabled:
                    self.stop(reason='locked')
                else:
                    self.audio_stream.stop(wipe_buffer=True)
                    wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
            for path in (self.trigger_path, self.out_trigger_path):
                if path.exists():
                    try:
                        path.unlink(missing_ok=True)
                    except OSError:
                        pass
            return
        self._consume_triggers()

    def _start_watchers(self) -> None:
        try:
            self.run_dir.mkdir(parents=True, exist_ok=True)
            self._trigger_monitor = Gio.File.new_for_path(str(self.trigger_path)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self._trigger_monitor.connect('changed', lambda *_: self.check_health())
        except (GLib.Error, OSError):
            self._trigger_monitor = None
        if self.out_trigger_path != self.trigger_path:
            try:
                self.out_dir.mkdir(parents=True, exist_ok=True)
                self._out_trigger_monitor = Gio.File.new_for_path(str(self.out_trigger_path)).monitor_file(
                    Gio.FileMonitorFlags.NONE, None
                )
                self._out_trigger_monitor.connect('changed', lambda *_: self.check_health())
            except (GLib.Error, OSError):
                self._out_trigger_monitor = None
        try:
            self.run_dir.mkdir(parents=True, exist_ok=True)
            self._lock_monitor = Gio.File.new_for_path(str(self.lock_path)).monitor_file(
                Gio.FileMonitorFlags.NONE, None
            )
            self._lock_monitor.connect('changed', lambda *_: self.check_health())
        except (GLib.Error, OSError):
            self._lock_monitor = None
        if (self._trigger_monitor is None or self._lock_monitor is None or
                (self.out_trigger_path != self.trigger_path and self._out_trigger_monitor is None)):
            self._poll_timer = GLib.timeout_add(300, self._on_poll_timer)

    def _on_poll_timer(self) -> bool:
        if self._stopped:
            return False
        self.check_health()
        return True

    def _start_tick(self) -> None:
        if GLib is None:
            return
        if self._tick_timer:
            GLib.source_remove(self._tick_timer)
        self._tick_timer = GLib.timeout_add(90, self._on_active_tick)

    def _stop_tick(self) -> None:
        if self._tick_timer and GLib is not None:
            GLib.source_remove(self._tick_timer)
        self._tick_timer = 0

    def _on_active_tick(self) -> bool:
        if self._stopped or not self.enabled:
            self._tick_timer = 0
            return False
        if self.is_locked():
            self.stop(reason='locked')
            return False
        now = time.monotonic()
        self._phase += 0.09
        if test_mode_enabled() or (now - self._last_route_probe_at >= 1.0):
            self._last_route_probe_at = now
            self.check_audio_route()

        if self.state == 'listening':
            rms = self.last_rms
            if test_mode_enabled() and rms < 0.04:
                rms = _TEST_ENVELOPE[self._envelope_step % len(_TEST_ENVELOPE)]
                self._envelope_step += 1
            self.last_rms *= 0.72
            self.bars = update_mini_bars(
                self.bars,
                rms,
                reduced_motion=self.is_reduced_motion(),
                phase=self._phase,
            )
            self._maybe_schedule_decode()
        else:
            self.bars = [0.16] * MINI_BAR_COUNT

        cur_margin = self._desired_bottom_margin()
        if cur_margin != self._last_bottom_margin:
            self._last_bottom_margin = cur_margin
            self._update_strip_margin(cur_margin)

        self._refresh_strip()
        return True

    def _start_socket(self) -> None:
        if self._server_sock is not None:
            return
        try:
            self.socket_path.parent.mkdir(parents=True, exist_ok=True)
            if self.socket_path.exists() or self.socket_path.is_symlink():
                self.socket_path.unlink(missing_ok=True)
            sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            sock.setblocking(False)
            sock.bind(str(self.socket_path))
            os.chmod(self.socket_path, 0o600)
            sock.listen(16)
            self._server_sock = sock
            if GLib is not None:
                if hasattr(GLib, 'unix_fd_add_full'):
                    self._server_watch = GLib.unix_fd_add_full(
                        GLib.PRIORITY_DEFAULT,
                        sock.fileno(),
                        GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
                        self._on_socket_accept,
                    )
                else:
                    self._server_watch = GLib.io_add_watch(
                        sock.fileno(),
                        GLib.PRIORITY_DEFAULT,
                        GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
                        self._on_socket_accept,
                    )
        except OSError as error:
            print(f'Live Captions socket unavailable: {error}', flush=True)
            self._server_sock = None

    def _on_socket_accept(self, _fd: int, condition) -> bool:
        if self._stopped or self._server_sock is None:
            return False
        if GLib is not None and int(condition) & int(GLib.IOCondition.ERR | GLib.IOCondition.HUP):
            return False
        while True:
            try:
                conn, _ = self._server_sock.accept()
            except (BlockingIOError, OSError):
                break
            self._handle_socket_conn(conn)
        return True

    def _handle_socket_conn(self, conn: socket.socket, *, expected_uid: int | None = None) -> bool:
        try:
            if not verify_peer_uid(conn, expected_uid=expected_uid):
                return False
            conn.settimeout(0.5)
            raw = conn.recv(_MAX_SOCK_LINE).decode('utf-8', errors='replace').strip()
            if not raw:
                return False
            if raw.startswith('{'):
                payload = json.loads(raw)
                if not isinstance(payload, dict):
                    return False
            else:
                parts = raw.splitlines()[0].strip().split(None, 1)
                payload = {'cmd': parts[0].lower()}
                if len(parts) > 1:
                    payload['arg'] = parts[1].strip()
            reply = self.handle_command(payload)
            conn.sendall((json.dumps(reply) + '\n').encode('utf-8'))
            return True
        except (OSError, ValueError):
            return False
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def handle_command(self, request: str | dict) -> dict:
        if isinstance(request, str):
            payload = {'cmd': request.strip().lower()}
        elif isinstance(request, dict):
            payload = request
        else:
            return {'ok': False, 'error': 'Invalid command payload'}

        cmd = str(payload.get('cmd') or payload.get('action') or '').strip().lower()
        extra: dict = {}

        if cmd == 'status':
            pass
        elif cmd == 'toggle':
            self.toggle()
        elif cmd == 'start':
            if not self.start():
                return {'ok': False, 'error': self._last_error or 'Cannot start Live Captions while locked.', **self.snapshot()}
        elif cmd in ('stop', 'close'):
            self.stop(reason='socket')
        elif cmd in ('source', 'set_source', 'toggle_source'):
            wanted = str(payload.get('source') or payload.get('arg') or '').strip().lower()
            if wanted:
                if wanted not in SOURCE_CHOICES:
                    return {'ok': False, 'error': f'Unknown source: {wanted}'}
                self.set_source(wanted)
            else:
                self.toggle_source()
        elif cmd in ('font_scale', 'fontscale', 'set_font_scale', 'toggle_font_scale'):
            wanted = str(payload.get('fontScale') or payload.get('font_scale') or payload.get('arg') or '').strip().lower()
            if wanted:
                if wanted not in FONT_SCALE_CHOICES:
                    return {'ok': False, 'error': f'Unknown fontScale: {wanted}'}
                self.set_font_scale(wanted)
            else:
                self.toggle_font_scale()
        elif cmd in ('model', 'set_model'):
            wanted = payload.get('model', payload.get('arg', ''))
            try:
                self.set_model(wanted)
            except ValueError as exc:
                return {'ok': False, 'error': str(exc)}
        elif cmd == 'copy':
            copied = self.copy_transcript()
            extra['copied'] = copied
            if not copied:
                return {'ok': False, 'copied': False, 'error': 'No transcript available to copy.', **self.snapshot()}
        elif cmd in ('editor', 'open_in_editor', 'open-in-editor', 'open_editor'):
            draft = self.open_in_editor()
            extra['draftPath'] = str(draft) if draft is not None else ''
            if draft is None:
                return {'ok': False, 'draftPath': '', 'error': 'No transcript available to open.', **self.snapshot()}
        elif cmd == 'clear':
            self.clear_transcript()
        elif cmd == 'inject':
            if not test_mode_enabled():
                return {'ok': False, 'error': 'Test injection requires LUMEN_CAPTIONS_TEST=1.'}
            if self.is_locked():
                return {'ok': False, 'error': 'Session is locked.'}
            lines = payload.get('lines')
            is_partial = bool(payload.get('partial', False))
            injected = False
            if isinstance(lines, list):
                for ln in lines:
                    if isinstance(ln, str) and self.ingest_caption(ln, partial=False):
                        injected = True
            text_val = payload.get('text') if 'text' in payload else payload.get('arg')
            if isinstance(text_val, str) and text_val.strip():
                if self.ingest_caption(text_val, partial=is_partial):
                    injected = True
            extra['injected'] = injected
        else:
            return {'ok': False, 'error': f'Unknown command: {cmd}'}

        return {
            'ok': True,
            **self.snapshot(),
            'displayLines': self.visible_lines(),
            **extra,
        }

    def shutdown(self) -> None:
        self._stopped = True
        self.stop(reason='shutdown')
        self.stream_worker.stop()
        wipe_ephemeral_chunks(self.xdg_runtime_dir, chunk_dir=self.chunk_dir)
        if self._poll_timer and GLib is not None:
            GLib.source_remove(self._poll_timer)
            self._poll_timer = 0
        if self._server_watch and GLib is not None:
            GLib.source_remove(self._server_watch)
            self._server_watch = 0
        if self._server_sock is not None:
            try:
                self._server_sock.close()
            except OSError:
                pass
            self._server_sock = None
        try:
            self.socket_path.unlink(missing_ok=True)
        except OSError:
            pass
        self._trigger_monitor = None
        self._out_trigger_monitor = None
        self._lock_monitor = None
        if self.window is not None:
            try:
                self.window.destroy()
            except Exception:
                pass
            self.window = None
            self.area = None
        self._pool.shutdown(wait=False)

    # --- Shared Strip Payload, Contrast & Appearance ---

    def is_reduced_motion(self) -> bool:
        return is_reduced_motion()

    def _desired_bottom_margin(self) -> int:
        dict_ctrl = getattr(self.desktop, 'dictation', None)
        if dict_ctrl is not None:
            is_open = getattr(dict_ctrl, 'is_open', None)
            if callable(is_open):
                try:
                    if is_open():
                        return STRIP_ABOVE_DICTATION_MARGIN
                except Exception:
                    pass
            elif getattr(dict_ctrl, 'state', 'idle') != 'idle':
                return STRIP_ABOVE_DICTATION_MARGIN
        return STRIP_BOTTOM_MARGIN

    def visible_lines(self) -> list[str]:
        return format_visible_caption_lines(
            self.transcript_lines,
            self.partial_line,
            font_scale=self.config.font_scale,
            max_lines=STRIP_VISIBLE_LINES,
        )

    def _placeholder_text(self) -> str:
        if self.state == 'unavailable':
            return 'Offline speech model required — prepare a model in System Settings → Dictation.'
        if self.config.source == SOURCE_MICROPHONE:
            if self.state == 'muted' or self._mic_muted:
                return 'Microphone is muted — unmute to caption speech.'
            return 'Listening to microphone…'
        return 'Listening to system audio…'

    def _header_title(self) -> str:
        if self.state == 'unavailable':
            return 'Live Captions · Model required'
        if self.config.source == SOURCE_MICROPHONE and (self.state == 'muted' or self._mic_muted):
            return 'Live Captions · Muted'
        return 'Live Captions'

    def _accessible_label(self) -> str:
        lines = self.visible_lines()
        src = SOURCE_LABELS.get(self.config.source, 'System Audio')
        if lines:
            return f'Live Captions ({src}): ' + ' '.join(lines)
        return f'Live Captions ({src}): {self._placeholder_text()}'

    def _palette(self) -> dict:
        settings = getattr(self.desktop, 'settings', None)
        appearance = getattr(settings, 'appearance', None)
        if appearance is not None and hasattr(appearance, 'effective_palette'):
            p = appearance.effective_palette()
            dark = p.get('scheme') == 'dark'
            bg = tuple(int(c) for c in p['card_bg'][:3])
            border = tuple(int(c) for c in p['card_border'][:3])
            ink = _ensure_wcag_aa(tuple(int(c) for c in p['fg_primary'][:3]), bg, 4.5)
            muted = _ensure_wcag_aa(tuple(int(c) for c in p['fg_secondary'][:3]), bg, 4.5)
            accent = tuple(int(c) for c in p['accent'][:3])
            raw_accent_txt = tuple(int(c) for c in p.get('accent_outline', accent)[:3])
            accent_txt = _ensure_wcag_aa(raw_accent_txt if dark else accent, bg, 4.5)
            return {
                'scheme': 'dark' if dark else 'light',
                'dark': dark,
                'card_bg': bg,
                'card_border': border,
                'fg_primary': ink,
                'fg_secondary': muted,
                'accent': accent,
                'accent_text': accent_txt,
            }
        bg = (24, 29, 40) if getattr(appearance, 'scheme', 'light') == 'dark' else (255, 255, 255)
        dark = bg[0] < 128
        border = (55, 63, 82) if dark else (203, 210, 224)
        ink_seed = (232, 237, 246) if dark else (32, 43, 67)
        muted_seed = (184, 197, 219) if dark else (69, 82, 106)
        accent_seed = (138, 168, 255) if dark else (66, 99, 235)
        return {
            'scheme': 'dark' if dark else 'light',
            'dark': dark,
            'card_bg': bg,
            'card_border': border,
            'fg_primary': _ensure_wcag_aa(ink_seed, bg, 4.5),
            'fg_secondary': _ensure_wcag_aa(muted_seed, bg, 4.5),
            'accent': (66, 99, 235),
            'accent_text': _ensure_wcag_aa(accent_seed, bg, 4.5),
        }

    def strip_payload(self) -> dict:
        pal = self._palette()
        dark = bool(pal['dark'])
        st_colors = dictation._status_colors(dark)
        reduced = self.is_reduced_motion()
        canvas_w, canvas_h, body_w, body_h = strip_dimensions(self.config.font_scale)
        lines = self.visible_lines()
        has_tx = self.has_transcript()
        copied_active = time.monotonic() < self._copied_until
        bottom_margin = self._desired_bottom_margin()
        self._last_bottom_margin = bottom_margin
        surface_alpha = 1.0 if reduced else 0.97
        font_family = (
            self.desktop.settings.appearance.state.get('font_family', 'Inter')
            if getattr(getattr(self.desktop, 'settings', None), 'appearance', None) is not None
            else 'Inter'
        )
        return {
            'state': self.state,
            'title': self._header_title(),
            'source': self.config.source,
            'sourceLabel': SOURCE_LABELS.get(self.config.source, 'System Audio'),
            'fontScale': self.config.font_scale,
            'captionFontSize': 17.5 if self.config.font_scale == FONT_SCALE_LARGE else 14.0,
            'lines': lines,
            'placeholder': self._placeholder_text(),
            'hasTranscript': has_tx,
            'copiedActive': copied_active,
            'copyLabel': 'Copied' if copied_active else 'Copy',
            'levels': list(self.bars),
            'reducedMotion': reduced,
            'transitionMs': 0 if reduced else 140,
            'radius': int(STRIP_RADIUS),
            'width': canvas_w,
            'height': canvas_h,
            'bodyWidth': body_w,
            'bodyHeight': body_h,
            'bottomMargin': bottom_margin,
            'accessibleLabel': self._accessible_label(),
            'dark': int(dark),
            'font': font_family,
            'surface': (*pal['card_bg'], surface_alpha),
            'border': (*pal['card_border'], 0.90),
            'ink': (*pal['fg_primary'], 1.0),
            'muted': (*pal['fg_secondary'], 1.0),
            'accent': (*pal['accent'], 1.0),
            'accentText': (*pal['accent_text'], 1.0),
            'success': (*st_colors['success'], 1.0),
            'warning': (*st_colors['warning'], 1.0),
        }

    def sync_appearance(self) -> None:
        if not self.enabled:
            return
        self._refresh_strip()

    def is_open(self) -> bool:
        if self.native_output is not None:
            return True
        return self.window is not None and self.window.get_visible()

    def _active_output_name(self) -> str:
        layers = getattr(self.desktop, 'layers', None)
        if layers is None or not layers.sizes:
            return ''
        switcher = getattr(self.desktop, 'switcher', None)
        for win in getattr(switcher, 'live_windows', None) or ():
            if isinstance(win, dict) and win.get('focused') and win.get('output') in layers.sizes:
                return win['output']
        return next(iter(layers.sizes))

    def _show_strip(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None:
            self._hide_gtk_strip()
            output = self._active_output_name()
            if output:
                self.native_serial += 1
                self.native_output = output
                layers.send('captionsBar', present=True, serial=self.native_serial, output=output, **self.strip_payload())
                return
        self._show_gtk_strip()

    def _resize_and_refresh_strip(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.native_output is not None:
            self.native_serial += 1
            layers.send('captionsBar', present=True, serial=self.native_serial, output=self.native_output, **self.strip_payload())
            return
        if self.window is not None and self.area is not None:
            cw, ch, _, _ = strip_dimensions(self.config.font_scale)
            self.area.set_size_request(cw, ch)
            self.window.resize(cw, ch)
            self.area.queue_draw()

    def _update_strip_margin(self, bottom_margin: int) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.native_output is not None:
            self.native_serial += 1
            layers.send('captionsBar', present=True, serial=self.native_serial, output=self.native_output, **self.strip_payload())
            return
        if self.window is not None and Layer is not None:
            Layer.set_margin(self.window, Layer.Edge.BOTTOM, int(bottom_margin))

    def _refresh_strip(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.native_output is not None:
            layers.send('captionsBar', present=True, serial=self.native_serial, output=self.native_output, **self.strip_payload())
            return
        if self.window is not None and self.area is not None:
            self.area.get_accessible().set_name(self._accessible_label())
            self.area.queue_draw()

    def _hide_strip(self) -> None:
        layers = getattr(self.desktop, 'layers', None)
        if layers is not None and self.native_output is not None:
            layers.send('captionsBar', present=False, serial=self.native_serial)
        self.native_output = None
        self._hide_gtk_strip()

    def dispatch_native(self, message: dict) -> None:
        if message.get('serial') != self.native_serial:
            return
        self._activate_strip_action(str(message.get('action') or ''))

    def _activate_strip_action(self, action: str) -> None:
        if action == 'source':
            self.toggle_source()
        elif action == 'fontScale':
            self.toggle_font_scale()
        elif action == 'copy':
            self.copy_transcript()
        elif action == 'editor':
            self.open_in_editor()
        elif action in ('close', 'dismiss', 'stop'):
            self.stop(reason='closed')

    def on_native_reset(self) -> None:
        self.native_output = None

    def on_native_fallback(self) -> None:
        self.native_output = None
        if self.enabled:
            self._show_gtk_strip()

    def on_monitor_removed(self, monitor) -> None:
        if self.window is not None and Layer is not None and Layer.get_monitor(self.window) == monitor:
            self._hide_gtk_strip()
            if self.enabled:
                self._show_gtk_strip()

    # --- GTK Layer-Shell OVERLAY Floating Caption Strip ---

    def _ensure_gtk_strip(self) -> bool:
        if self.window is not None:
            return True
        if self.surface_factory is None or Gtk is None or Layer is None:
            return False
        cw, ch, _, _ = strip_dimensions(self.config.font_scale)
        win = self.surface_factory('captions', Layer.Layer.OVERLAY, [Layer.Edge.BOTTOM])
        Layer.set_margin(win, Layer.Edge.BOTTOM, self._desired_bottom_margin())
        Layer.set_exclusive_zone(win, -1)
        Layer.set_keyboard_mode(win, Layer.KeyboardMode.NONE)
        win.set_app_paintable(True)
        win.set_decorated(False)
        win.set_resizable(False)
        win.set_default_size(cw, ch)
        win.add_events(Gdk.EventMask.KEY_PRESS_MASK)
        win.connect('key-press-event', self._on_gtk_key)
        win.connect('delete-event', lambda *_: (self.stop(reason='closed'), True)[1])

        area = Gtk.DrawingArea()
        area.set_size_request(cw, ch)
        area.set_can_focus(True)
        area.add_events(
            Gdk.EventMask.POINTER_MOTION_MASK
            | Gdk.EventMask.LEAVE_NOTIFY_MASK
            | Gdk.EventMask.BUTTON_PRESS_MASK
            | Gdk.EventMask.BUTTON_RELEASE_MASK
        )
        area.connect('draw', self._draw_gtk_strip)
        area.connect('motion-notify-event', self._on_gtk_motion)
        area.connect('leave-notify-event', self._on_gtk_leave)
        area.connect('button-press-event', self._on_gtk_press)
        area.connect('button-release-event', self._on_gtk_release)
        acc = area.get_accessible()
        if Atk is not None:
            acc.set_role(Atk.Role.STATUSBAR)
        acc.set_name(self._accessible_label())
        acc.set_description('Live Captions strip. Toggle source, text size, copy transcript, open in Editor, or close.')
        win.add(area)
        area.show()
        self.window = win
        self.area = area
        return True

    def _show_gtk_strip(self) -> None:
        if not self._ensure_gtk_strip():
            return
        cw, ch, _, _ = strip_dimensions(self.config.font_scale)
        display = Gdk.Display.get_default()
        if display is not None and display.get_n_monitors() > 0:
            mon = next(iter(getattr(self.desktop, 'views', None) or {}), display.get_monitor(0))
            Layer.set_monitor(self.window, mon)
            self._gtk_output_monitor = mon
            geom = mon.get_geometry()
            if geom.width > 80 and cw > geom.width - 16:
                cw = max(320, geom.width - 16)
        Layer.set_margin(self.window, Layer.Edge.BOTTOM, self._desired_bottom_margin())
        self.area.set_size_request(cw, ch)
        self.window.resize(cw, ch)
        self.area.get_accessible().set_name(self._accessible_label())
        self.window.show_all()
        self.area.queue_draw()

    def _hide_gtk_strip(self) -> None:
        self._hover_btn = ''
        self._pressed_btn = ''
        if self.window is not None:
            self.window.hide()

    def _current_gtk_rects(self) -> dict[str, tuple[float, float, float, float]]:
        w = float(self.area.get_allocated_width()) if self.area is not None else float(STRIP_CANVAS_W)
        if w < 100:
            w = float(STRIP_CANVAS_W)
        body_w = min(float(STRIP_BODY_W), max(280.0, w - 24.0))
        return strip_button_rects(w, body_w, self.config.source)

    def _hit_gtk_button(self, x: float, y: float) -> str:
        has_tx = self.has_transcript()
        for name, (bx, by, bw, bh) in self._current_gtk_rects().items():
            if bx <= x <= bx + bw and by <= y <= by + bh:
                if name in ('copy', 'editor') and not has_tx:
                    return ''
                return name
        return ''

    def _on_gtk_key(self, _win, event) -> bool:
        if event.keyval == Gdk.KEY_Escape:
            self.stop(reason='closed')
            return True
        return False

    def _on_gtk_motion(self, _area, event) -> bool:
        nxt = self._hit_gtk_button(event.x, event.y)
        if nxt != self._hover_btn:
            self._hover_btn = nxt
            self.area.queue_draw()
        return True

    def _on_gtk_leave(self, _area, _event) -> bool:
        if self._hover_btn:
            self._hover_btn = ''
            self.area.queue_draw()
        return True

    def _on_gtk_press(self, _area, event) -> bool:
        if event.button != 1:
            return False
        self._pressed_btn = self._hit_gtk_button(event.x, event.y)
        self.area.queue_draw()
        return True

    def _on_gtk_release(self, _area, event) -> bool:
        if event.button != 1:
            return False
        target = self._hit_gtk_button(event.x, event.y)
        was = self._pressed_btn
        self._pressed_btn = ''
        if target and target == was:
            self._activate_strip_action(target)
        else:
            self.area.queue_draw()
        return True

    def _draw_pango(
        self,
        ctx,
        text: str,
        x: float,
        y: float,
        max_w: float,
        *,
        size: float,
        bold: bool,
        rgba,
        font_family: str,
        tabular: bool = True,
        align_center: bool = False,
    ) -> float:
        layout = PangoCairo.create_layout(ctx)
        desc = Pango.FontDescription()
        desc.set_family(font_family or 'Inter')
        desc.set_absolute_size(size * Pango.SCALE)
        desc.set_weight(Pango.Weight.SEMIBOLD if bold else Pango.Weight.NORMAL)
        layout.set_font_description(desc)
        if tabular:
            attrs = Pango.AttrList()
            attrs.insert(Pango.attr_font_features_new('tnum=1'))
            layout.set_attributes(attrs)
        layout.set_ellipsize(Pango.EllipsizeMode.END)
        layout.set_single_paragraph_mode(True)
        layout.set_width(int(max(8.0, max_w) * Pango.SCALE))
        if align_center:
            layout.set_alignment(Pango.Alignment.CENTER)
        layout.set_text(text, -1)
        _ink_r, log_r = layout.get_pixel_extents()
        ctx.save()
        ctx.set_source_rgba(*rgba)
        ctx.move_to(round(x), round(y - log_r.height * 0.5))
        PangoCairo.show_layout(ctx, layout)
        ctx.restore()
        return float(log_r.width)

    def _draw_gtk_strip(self, area, ctx) -> bool:
        data = self.strip_payload()
        w = float(area.get_allocated_width())
        h = float(area.get_allocated_height())
        ctx.save()
        ctx.set_operator(cairo.OPERATOR_CLEAR)
        ctx.paint()
        ctx.restore()

        pw = min(float(data['bodyWidth']), max(280.0, w - 24.0))
        ph = float(data['bodyHeight'])
        px = round((w - pw) * 0.5)
        py = 8.0
        radius = float(data['radius'])  # HIG Temporary raised surface radius = 12
        dark = bool(data['dark'])
        reduced = bool(data['reducedMotion'])

        if not reduced:
            for i in range(6, 0, -1):
                _rounded_rect(ctx, px - i * 0.85, py + i * 1.15, pw + i * 1.7, ph + i * 0.9, radius + i * 0.65)
                ctx.set_source_rgba(0.03, 0.06, 0.14, (0.046 if dark else 0.026) * (7 - i) / 6.0)
                ctx.fill()

        surf_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['surface']))
        border_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['border']))
        ink_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['ink']))
        muted_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['muted']))
        accent_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['accent']))
        accent_txt_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['accentText']))
        success_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['success']))
        warning_rgba = tuple(v / 255.0 if i < 3 else v for i, v in enumerate(data['warning']))

        _rounded_rect(ctx, px + 0.5, py + 0.5, pw - 1.0, ph - 1.0, radius)
        ctx.set_source_rgba(*surf_rgba)
        ctx.fill_preserve()
        ctx.set_source_rgba(*border_rgba)
        ctx.set_line_width(1.0)
        ctx.stroke()

        state_col = (
            warning_rgba if data['state'] in ('muted', 'unavailable')
            else success_rgba if data['source'] == SOURCE_MICROPHONE
            else accent_rgba
        )

        # Leading mini level bars + status title
        well_x, well_y, well_w, well_h = px + 12.0, py + 9.0, 34.0, 24.0
        _rounded_rect(ctx, well_x, well_y, well_w, well_h, 7.0)
        ctx.set_source_rgba(state_col[0], state_col[1], state_col[2], 0.16 if dark else 0.12)
        ctx.fill()
        levels = data['levels']
        bar_w, bar_gap = 2.8, 2.7
        total_bw = MINI_BAR_COUNT * bar_w + (MINI_BAR_COUNT - 1) * bar_gap
        bx0 = well_x + (well_w - total_bw) * 0.5
        for idx in range(MINI_BAR_COUNT):
            amp = max(0.16, min(1.0, float(levels[idx] if idx < len(levels) else 0.16)))
            bh = max(3.5, amp * 15.0)
            by = well_y + (well_h - bh) * 0.5
            _rounded_rect(ctx, bx0 + idx * (bar_w + bar_gap), by, bar_w, bh, bar_w * 0.5)
            ctx.set_source_rgba(state_col[0], state_col[1], state_col[2], 0.94 if data['state'] == 'listening' else 0.58)
            ctx.fill()

        rects = strip_button_rects(w, pw, data['source'])
        header_mid_y = py + 21.0
        font_family = data['font']
        title_max_w = max(60.0, rects['source'][0] - (well_x + well_w + 14.0))
        self._draw_pango(
            ctx, data['title'], well_x + well_w + 10.0, header_mid_y, title_max_w,
            size=12.5, bold=True, rgba=ink_rgba, font_family=font_family,
        )

        # Action pills: Source, Aa, Copy, Editor, Close
        has_tx = bool(data['hasTranscript'])
        for key, label in (
            ('source', data['sourceLabel']),
            ('fontScale', 'Aa'),
            ('copy', data['copyLabel']),
            ('editor', 'Editor'),
            ('close', '×'),
        ):
            bx, by, bw, bh = rects[key]
            enabled = has_tx if key in ('copy', 'editor') else True
            toggled = (
                (key == 'source' and data['source'] == SOURCE_MICROPHONE)
                or (key == 'fontScale' and data['fontScale'] == FONT_SCALE_LARGE)
                or (key == 'copy' and bool(data['copiedActive']))
            )
            hovered = enabled and (self._hover_btn == key)
            pressed = enabled and (self._pressed_btn == key)
            btn_r = bh * 0.5 if key == 'close' else 8.0
            _rounded_rect(ctx, bx, by, bw, bh, btn_r)

            if key == 'close' and (hovered or pressed):
                ctx.set_source_rgba(0.82, 0.18, 0.28, 0.20 if pressed else 0.13)
                ctx.fill_preserve()
                ctx.set_source_rgba(0.82, 0.18, 0.28, 0.45)
            elif toggled:
                ctx.set_source_rgba(accent_rgba[0], accent_rgba[1], accent_rgba[2], 0.24 if pressed else (0.19 if dark else 0.13))
                ctx.fill_preserve()
                ctx.set_source_rgba(accent_txt_rgba[0], accent_txt_rgba[1], accent_txt_rgba[2], 0.65)
            else:
                wash = 0.16 if pressed else (0.10 if hovered else (0.07 if dark else 0.045))
                if not enabled:
                    wash = 0.03
                ctx.set_source_rgba(ink_rgba[0], ink_rgba[1], ink_rgba[2], wash)
                ctx.fill_preserve()
                ctx.set_source_rgba(border_rgba[0], border_rgba[1], border_rgba[2], 0.72 if enabled else 0.35)
            ctx.set_line_width(1.0)
            ctx.stroke()

            fg = (
                (muted_rgba[0], muted_rgba[1], muted_rgba[2], 0.46) if not enabled
                else accent_txt_rgba if toggled
                else ink_rgba
            )
            self._draw_pango(
                ctx, label, bx, by + bh * 0.5, bw,
                size=14.0 if key == 'close' else 11.5,
                bold=True, rgba=fg, font_family=font_family, align_center=True,
            )

        # Hairline rule
        div_y = py + 40.5
        ctx.set_source_rgba(ink_rgba[0], ink_rgba[1], ink_rgba[2], 0.10)
        ctx.rectangle(px + 12.0, div_y, pw - 24.0, 1.0)
        ctx.fill()

        # Up to 2 crisp wrapped lines of live captions
        cap_size = float(data['captionFontSize'])
        line_h = 25.0 if data['fontScale'] == FONT_SCALE_LARGE else 21.0
        lines = data['lines']
        text_x = px + 14.0
        text_w = pw - 28.0
        first_mid_y = div_y + 15.0 + (2.0 if data['fontScale'] == FONT_SCALE_LARGE else 1.0)

        if lines:
            for idx, ln in enumerate(lines[:STRIP_VISIBLE_LINES]):
                self._draw_pango(
                    ctx, ln, text_x, first_mid_y + idx * line_h, text_w,
                    size=cap_size, bold=False, rgba=ink_rgba, font_family=font_family,
                    tabular=True,
                )
        else:
            ph_col = warning_rgba if data['state'] in ('muted', 'unavailable') else muted_rgba
            self._draw_pango(
                ctx, data['placeholder'], text_x, first_mid_y + line_h * 0.42, text_w,
                size=cap_size - 0.5, bold=False, rgba=ph_col, font_family=font_family,
                tabular=True,
            )
        return True
