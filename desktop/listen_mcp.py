# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline transcripts for Listen, and its helpers for `lumen-mcp`.

- Only audio files on this computer are read, through one checked descriptor. There is no
  network access and no microphone here. Live radio and remote addresses are refused.
- The working copy of the audio is private and is removed on every outcome.
- Every time in a transcript is a position in the file, also when only a chapter was read.
- `LumenListen` runs this file as a child process, which prints one JSON object per line:
    listen_mcp.py --transcribe-stream AUDIO [--start-seconds S] [--duration-seconds D]
    listen_mcp.py --lookup-cached AUDIO [--start-seconds S] [--duration-seconds D]
    listen_mcp.py --summarize-assistant AUDIO --title TITLE [--transcript-json FILE]
  The last one leaves an unsent draft in Assistant over its local socket.
"""
from __future__ import annotations

import argparse
from contextlib import contextmanager
import ctypes
import fcntl
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote, urlsplit
import wave

TIER_READ = 'read'
TIER_DRAFT = 'draft'

LISTEN_BUS = 'org.lumenstep.music'
REMOTE_REFUSAL = 'Download the episode first or choose a local audio file.'
MODEL_MISSING = 'Install a speech model in System Settings → Input Devices → Voice Dictation, then try again.'
LOCKED = 'Session is locked.'

NICE = 15
WHISPER_THREADS = 6
SAMPLE_RATE = 16000
DEFAULT_SLICE_SECONDS = 3600
MAX_SLICE_SECONDS = 14400
MAX_POSITION_SECONDS = 864000  # Listen accepts ten days of audio per book.
MAX_RESULT_BYTES = 64 * 1024
MAX_STAGED_BYTES = 120 * 1024  # Assistant reads 128 KB of a staged file.
MAX_TRANSCRIPT_BYTES = 16 * 1024 * 1024
MAX_CACHE_FILES = 400
WORKER_TIMEOUT = 2 * 3600

_AUDIO = frozenset('.mp3 .m4a .m4b .flac .ogg .oga .opus .wav .aif .aiff .au'.split())
# Real audio containers only. A playlist renamed to .mp3 could name other files.
_FORMATS = 'mp3,aac,flac,ogg,wav,w64,aiff,au,mov,mp4,m4a,3gp,3g2,mj2'
_MODELS = ('ggml-large-v3-turbo-q5_0.bin', 'ggml-medium.en-q8_0.bin', 'ggml-small.en-q8_0.bin')
_CPU_MODELS = ('small.en', 'distil-medium.en')


class ListenError(RuntimeError):
    """A problem worded for the person who asked."""


def _runtime_dir() -> Path:
    return Path(os.environ.get('LUMEN_RUN') or os.environ.get('XDG_RUNTIME_DIR')
                or f'/tmp/lumen-runtime-{os.getuid()}')


def session_locked() -> bool:
    return (_runtime_dir() / 'locked').exists()


def timestamp(seconds: float) -> str:
    """MM:SS, or H:MM:SS from one hour."""
    whole = max(0, int(seconds))
    clock = f'{whole // 60 % 60:02}:{whole % 60:02}'
    return f'{whole // 3600}:{clock}' if whole >= 3600 else clock


# ============================================================================
# Opening one audio file
# ============================================================================

def _is_remote(path) -> bool:
    text = str(path or '').strip()
    # pathlib folds "https://host" into "https:/host".
    return bool(re.match(r'(?i)[a-z][a-z0-9+.-]+:/', text)) and not text.lower().startswith('file:/')


def _local_path(path) -> Path:
    if _is_remote(path):
        raise ListenError(REMOTE_REFUSAL)
    text = str(path or '').strip()
    if text.lower().startswith('file:/'):
        address = urlsplit(text)
        if address.netloc not in ('', 'localhost'):
            raise ListenError(REMOTE_REFUSAL)
        text = unquote(address.path)
    if not text:
        raise ValueError('Give the path of an audio file.')
    return Path(os.path.abspath(Path(text).expanduser()))


def _supported(path: Path) -> bool:
    # Listen stores a downloaded episode under its ID, without a suffix.
    episode = path.parent.name == 'Downloads' and re.fullmatch('[0-9a-f]{64}', path.name)
    return path.suffix.lower() in _AUDIO or bool(episode)


def _identity(info: os.stat_result) -> str:
    # Device numbers can change between boots, so they are left out.
    return f'{info.st_ino}:{info.st_size}:{info.st_mtime_ns}'


@contextmanager
def _open_audio(path, home_dir: Path | None = None, is_locked=session_locked):
    """Yield (path, descriptor, identity) for an audio file that the person owns."""
    from recall import is_credential_path

    if is_locked():
        raise PermissionError(LOCKED)
    target = _local_path(path)
    home = home_dir or Path.home()
    if is_credential_path(target, home) or is_credential_path(target.resolve(), home):
        raise PermissionError('Access to credential and key directories is blocked.')
    if target.is_symlink():
        raise ValueError(f'{target.name} is a link. Open the original audio file.')
    if not _supported(target):
        raise ValueError('Choose an MP3, M4A, M4B, FLAC, Ogg, Opus, WAV, AIFF or AU file.')
    # O_NOFOLLOW settles the race that the friendlier check above leaves open.
    fd = os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f'{target.name} is not a regular file.')
        if info.st_uid != os.getuid():
            raise PermissionError(f'{target.name} belongs to another user.')
        yield target, fd, _identity(info)
    finally:
        os.close(fd)


def _seconds(value, name: str, default: float, limit: float) -> float:
    if value is None:
        return float(default)
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value < math.inf:
        raise ValueError(f'{name} must be zero or a positive number.')
    return min(float(value), limit)


# ============================================================================
# Private working audio
# ============================================================================

@contextmanager
def private_folder(size: float):
    """Hold the working audio. Neither cancellation nor failure leaves it behind."""
    def keep(action):
        signal.pthread_sigmask(action, {signal.SIGTERM})
    roots = [folder for folder in (os.environ.get('XDG_RUNTIME_DIR'), tempfile.gettempdir())
             if folder and os.access(folder, os.W_OK)]
    parent = next((folder for folder in roots if shutil.disk_usage(folder).free >= size), None)
    if parent is None:
        raise ListenError('There is not enough free space to transcribe this. Choose a chapter or free some space.')
    keep(signal.SIG_BLOCK)
    try:
        folder = tempfile.mkdtemp(prefix='lumen-listen-tx-', dir=parent)  # 0700
        try:
            keep(signal.SIG_UNBLOCK)
            yield Path(folder)
        finally:
            keep(signal.SIG_BLOCK)
            shutil.rmtree(folder)
    finally:
        keep(signal.SIG_UNBLOCK)


def _polite(command) -> list[str]:
    return ['nice', '-n', str(max(0, NICE - os.nice(0))), *map(str, command)]


def _probe(fd: int) -> float:
    """Length in seconds, or 0 when the file does not say. Refuse files without sound."""
    result = subprocess.run(_polite([
        'ffprobe', '-v', 'error', '-protocol_whitelist', 'file', '-format_whitelist', _FORMATS,
        '-select_streams', 'a:0', '-show_entries', 'stream=codec_type,duration:format=duration',
        '-of', 'json', f'/proc/self/fd/{fd}']),
        pass_fds=(fd,), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=30)
    try:
        found = json.loads(result.stdout)
        stream = found['streams'][0]
    except (ValueError, KeyError, IndexError):
        raise ListenError('Cannot read this audio. Choose a playable file without DRM.') from None
    for raw in (stream.get('duration'), found.get('format', {}).get('duration')):
        try:
            if 0 < float(raw) < math.inf:
                return float(raw)
        except (TypeError, ValueError):
            pass
    return 0.0


def _extract(fd: int, wav: Path, start: float, duration: float | None) -> float:
    """Write 16 kHz mono PCM and return its length in seconds."""
    os.close(os.open(wav, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600))
    result = subprocess.run(_polite([
        'ffmpeg', '-nostdin', '-v', 'error', '-y', '-threads', '2',
        '-protocol_whitelist', 'file', '-format_whitelist', _FORMATS,
        *(('-ss', f'{start:.3f}') if start else ()), *(('-t', f'{duration:.3f}') if duration else ()),
        '-i', f'/proc/self/fd/{fd}', '-map', '0:a:0', '-vn', '-sn', '-dn', '-map_metadata', '-1',
        # Pad a late track, so that sample zero is the start of the slice.
        '-af', 'aresample=async=1:first_pts=0', '-ac', '1', '-ar', SAMPLE_RATE,
        '-c:a', 'pcm_s16le', '-f', 'wav', wav]),
        pass_fds=(fd,), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if result.returncode:
        raise ListenError('Cannot read this audio. Check the file and free space, then try again.')
    with wave.open(str(wav)) as audio:
        return audio.getnframes() / SAMPLE_RATE


# ============================================================================
# Speech recognition
# ============================================================================

def fixture() -> dict | None:
    """Fixed phrases for offline tests, or None in an ordinary session.

    `segments` hold `start_ms`, `end_ms` and `text` measured from the start of the slice,
    as recognition reports them. `unavailable` acts as if no speech model were installed.
    """
    path = os.environ.get('LUMEN_LISTEN_TRANSCRIBE_FIXTURE')
    if not path and os.environ.get('XDG_RUNTIME_DIR'):
        path = os.path.join(os.environ['XDG_RUNTIME_DIR'], 'lumen-listen-test.json')
        path = path if os.path.isfile(path) else None
    if path:
        return dict(json.loads(Path(path).read_text(encoding='utf-8')))
    return {} if os.environ.get('LUMEN_LISTEN_TEST') == '1' else None


_SAMPLE = ('Welcome back to the show.', 'Today we follow the river from its source to the sea.',
           'Start with a map, then walk the first mile.', 'Listen for the water before you see it.',
           'The harbor lights come on at dusk.', 'Thanks for listening. See you next time.')


def _sample_phrases(sample: dict, seconds: float) -> list[tuple]:
    time.sleep(min(30, float(sample.get('delay') or 0)))
    if 'segments' in sample:
        return [(s['start_ms'], s['end_ms'], s['text']) for s in sample['segments']]
    step = seconds * 1000 / len(_SAMPLE)
    return [(round(i * step), round((i + .9) * step), text) for i, text in enumerate(_SAMPLE)]


def find_whisper() -> tuple[str, Path] | None:
    """The installed whisper.cpp command and the best local model."""
    commands = (os.environ.get('LUMEN_WHISPER_CLI'), '/usr/lib/lumenstep/opt/lumen/whisper-cli',
                '/opt/lumen/whisper-cli', shutil.which('whisper-cli'))
    command = next((c for c in commands if c and os.access(c, os.X_OK) and Path(c).is_file()), None)
    data = os.environ.get('XDG_DATA_HOME') or Path.home() / '.local/share'
    models = [Path(os.environ['LUMEN_WHISPER_MODEL'])] if os.environ.get('LUMEN_WHISPER_MODEL') else []
    for folder in (os.environ.get('LUMEN_WHISPER_DIR'), Path(data, 'lumenstep/whisper'),
                   '/usr/share/lumenstep/whisper'):
        if folder:
            models += [Path(folder, name) for name in _MODELS] + sorted(Path(folder).glob('ggml-*.bin'))
    model = next((m for m in models if m.is_file() and m.stat().st_size), None)
    return (command, model) if command and model else None


def find_backend() -> dict:
    """Prefer whisper.cpp. Use faster-whisper only when that command is absent."""
    found = find_whisper()
    if found:
        return {'backend': 'whisper.cpp', 'command': found[0], 'model': found[1]}
    if importlib.util.find_spec('faster_whisper') is not None:
        return {'backend': 'faster-whisper'}
    raise ListenError(MODEL_MISSING)


def _gpu_available() -> bool:
    return any(os.access(node, os.R_OK | os.W_OK) for node in Path('/dev/dri').glob('renderD*'))


def _run_whisper(command: str, model: Path, wav: Path, report) -> list[tuple]:
    output = wav.with_suffix('.json')
    base = [command, '-m', model, '-f', wav, '-t', WHISPER_THREADS, '-np', '-pp', '-sns', '-ml', 120, '-sow',
            '-l', 'en' if '.en' in model.name else 'auto', '-oj', '-of', output.with_suffix('')]
    # A model may not fit in video memory. The processor always works.
    for extra in ([], ['-ng']) if _gpu_available() else (['-ng'],):
        with subprocess.Popen(_polite(base + extra), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.PIPE, text=True, errors='replace') as proc:
            try:
                for line in proc.stderr:
                    if found := re.search(r'progress\s*=\s*(\d+)%', line):
                        report(min(99, int(found[1])))
                if proc.wait() == 0 and output.is_file():
                    phrases = json.loads(output.read_text(errors='replace'))['transcription']
                    return [(p['offsets']['from'], p['offsets']['to'], p['text']) for p in phrases]
            finally:
                if proc.poll() is None:
                    proc.kill()
    raise ListenError('Cannot transcribe this audio. Check the speech model and try again.')


_FASTER_WHISPER = '''
import json, sys
from faster_whisper import WhisperModel
options, wav = json.loads(sys.argv[1]), sys.argv[2]
for name in options.pop("models"):
    try:
        model = WhisperModel(name, **options)
        break
    except Exception:
        model = None
if model is None:
    sys.exit(3)
for part in model.transcribe(wav, vad_filter=True)[0]:
    print(json.dumps([part.start, part.end, part.text]), flush=True)
'''


def _run_faster_whisper(wav: Path, seconds: float, report) -> list[tuple]:
    options = {'models': _CPU_MODELS, 'device': 'cpu', 'compute_type': 'int8',
               'cpu_threads': WHISPER_THREADS, 'local_files_only': True}
    phrases = []
    environment = {**os.environ, 'HF_HUB_OFFLINE': '1'}
    with subprocess.Popen(_polite([sys.executable, '-c', _FASTER_WHISPER, json.dumps(options), wav]),
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True, env=environment) as proc:
        try:
            for line in proc.stdout:
                start, end, text = json.loads(line)
                phrases.append((round(start * 1000), round(end * 1000), text))
                report(min(99, int(100 * end / max(1, seconds))))
            status = proc.wait()
        finally:
            if proc.poll() is None:
                proc.kill()
    if status == 3:
        raise ListenError(MODEL_MISSING)
    if status:
        raise ListenError('Cannot transcribe this audio. Check the speech model and try again.')
    return phrases


# Whisper names sounds in brackets, for example [BLANK_AUDIO] or (wind blowing).
_NOISE = re.compile(r'\[[A-Z_ ]+\]')
_SOUND_ONLY = re.compile(r'[\[(*♪][^\])]*[\])*♪]')


def normalize_segments(phrases, offset_ms: int, length_ms: int) -> list[dict]:
    """Clean phrases and place them on the clock of the whole file."""
    segments = []
    for start, end, text in phrases:
        text = _NOISE.sub(' ', str(text))
        text = ' '.join(''.join(c if c.isprintable() else ' ' for c in text).split())
        if not text or _SOUND_ONLY.fullmatch(text) or not any(c.isalnum() for c in text):
            continue
        start = max(0, int(start))
        if start >= length_ms:
            continue
        end = max(start + 1, min(length_ms, int(end)))
        segments.append(_segment(start + offset_ms, end + offset_ms, text))
    return segments


def _segment(start_ms: int, end_ms: int, text: str) -> dict:
    return {'start_ms': start_ms, 'end_ms': end_ms, 'start_seconds': start_ms / 1000,
            'end_seconds': end_ms / 1000, 'timestamp': timestamp(start_ms / 1000), 'text': text}


# ============================================================================
# Transcript cache
# ============================================================================

def cache_dir() -> Path:
    if os.environ.get('LUMEN_PERSONAL') == '1':
        return Path(os.environ.get('XDG_CACHE_HOME') or Path.home() / '.cache', 'lumenstep/listen-transcripts')
    return _runtime_dir() / 'lumen-listen-transcripts'


def _cache_file(identity: str, start_ms: int, end_ms: int) -> Path:
    # Sample phrases must never stand in for real speech.
    kind = 'sample' if fixture() is not None else 'speech'
    key = hashlib.sha256(f'{kind}\n{identity}\n{start_ms}\n{end_ms}'.encode()).hexdigest()
    return cache_dir() / f'{key}.json'


def _read_private(path: Path, limit: int = MAX_TRANSCRIPT_BYTES) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > limit:
            raise ValueError(f'{path.name} is not a private transcript.')
        return handle.read(limit)


def _load(identity: str, start_ms: int, end_ms: int) -> dict | None:
    try:
        saved = json.loads(_read_private(_cache_file(identity, start_ms, end_ms)))
        return {'duration_seconds': float(saved['duration_seconds']),
                'segments': [_segment(int(s), int(e), str(t)) for s, e, t in saved['segments']]}
    except (OSError, ValueError, KeyError, TypeError):
        return None


def _write_private(path: Path, data: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    with os.fdopen(fd, 'wb') as handle:
        handle.write(data)


def _store(identity: str, start_ms: int, end_ms: int, result: dict) -> None:
    """Remember a transcript. Failing to do so never costs the transcript itself."""
    target = _cache_file(identity, start_ms, end_ms)
    partial = target.with_name(f'.{secrets.token_hex(6)}.part')
    record = {'duration_seconds': result['duration_seconds'],
              'segments': [(s['start_ms'], s['end_ms'], s['text']) for s in result['segments']]}
    try:
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        target.parent.chmod(0o700)
        try:
            _write_private(partial, json.dumps(record, ensure_ascii=False).encode('utf-8', 'replace'))
            os.replace(partial, target)
        finally:
            partial.unlink(missing_ok=True)
        saved = sorted(target.parent.glob('*.json'), key=lambda p: p.stat().st_mtime, reverse=True)
        for old in saved[MAX_CACHE_FILES:]:
            old.unlink(missing_ok=True)
    except OSError:
        pass


def _lookup(identity: str, start_ms: int, end_ms: int) -> dict | None:
    """Find this slice. An end of 0 stands for the end of the file."""
    found = _load(identity, start_ms, end_ms)
    if found is None and (start_ms or end_ms):
        found = _load(identity, 0, 0)  # The whole file already answers for each of its chapters.
        if found is not None:
            length = round(found['duration_seconds'] * 1000)
            if start_ms >= length:
                return None
            end = min(end_ms, length) if end_ms else length
            found = {'duration_seconds': (end - start_ms) / 1000,
                     'segments': [s for s in found['segments'] if s['end_ms'] > start_ms and s['start_ms'] < end]}
    return found


def _slice(start, duration) -> tuple[float, float | None, int, int]:
    start = _seconds(start, 'start_seconds', 0, MAX_POSITION_SECONDS)
    if duration is not None:
        duration = _seconds(duration, 'duration_seconds', 0, MAX_POSITION_SECONDS) or None
    first = round(start * 1000)
    return start, duration, first, first + max(1, round(duration * 1000)) if duration else 0


def _result(target: Path, start: float, found: dict, *, cached: bool) -> dict:
    result = {'ok': True, 'cached': cached, 'path': str(target), 'start_seconds': start, **found}
    if not found['segments']:
        result['note'] = 'No speech found.'
    return result


def lookup_cached_transcript(path, *, start_seconds: float = 0, duration_seconds: float | None = None,
                             home_dir: Path | None = None, is_locked=session_locked) -> dict | None:
    """Return a saved transcript without starting any work, or None."""
    start, _, start_ms, end_ms = _slice(start_seconds, duration_seconds)
    with _open_audio(path, home_dir, is_locked) as (target, _, identity):
        found = _lookup(identity, start_ms, end_ms)
        return _result(target, start, found, cached=True) if found else None


@contextmanager
def _one_at_a_time():
    """Recognition keeps the processor and GPU busy, so requests take turns."""
    fd = os.open(_runtime_dir() / 'lumen-listen-tx.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def transcribe_audio(path, *, start_seconds: float = 0, duration_seconds: float | None = None,
                     home_dir: Path | None = None, is_locked=session_locked, report=lambda percent: None) -> dict:
    """Transcribe one local file, or a slice of it, on this computer."""
    start, duration, start_ms, end_ms = _slice(start_seconds, duration_seconds)
    with _open_audio(path, home_dir, is_locked) as (target, fd, identity):
        if found := _lookup(identity, start_ms, end_ms):
            return _result(target, start, found, cached=True)
        sample = fixture()
        if sample is None:
            backend = find_backend()
        elif sample.get('unavailable'):
            raise ListenError(MODEL_MISSING)
        report(0)
        with _one_at_a_time():
            if found := _lookup(identity, start_ms, end_ms):
                return _result(target, start, found, cached=True)
            length = _probe(fd)
            if length and start >= length:
                raise ValueError('That start is after the end of the audio.')
            expected = min(duration or math.inf, length - start if length else math.inf)
            expected = expected if expected < math.inf else DEFAULT_SLICE_SECONDS
            with private_folder(expected * SAMPLE_RATE * 2 + 2**26) as folder:
                wav = folder / 'audio.wav'
                seconds = _extract(fd, wav, start, duration)
                if not seconds:
                    raise ValueError('That start is after the end of the audio.' if start else 'This audio is empty.')
                if sample is not None:
                    phrases = _sample_phrases(sample, seconds)
                elif backend['backend'] == 'whisper.cpp':
                    phrases = _run_whisper(backend['command'], backend['model'], wav, report)
                else:
                    phrases = _run_faster_whisper(wav, seconds, report)
        if _identity(target.lstat()) != identity or _identity(os.fstat(fd)) != identity:
            raise ListenError('The audio changed. Try again.')
        found = {'duration_seconds': round(seconds, 3),
                 'segments': normalize_segments(phrases, start_ms, round(seconds * 1000))}
        # A limit past the end is the same request as no limit.
        whole = not start_ms and (not end_ms or (length and end_ms >= length * 1000))
        _store(identity, start_ms, 0 if whole else end_ms, found)
        return _result(target, start, found, cached=False)


# ============================================================================
# Handing a transcript to Assistant
# ============================================================================

def _redact(text) -> str:
    from lumen_mcp import redact_listen_text

    return redact_listen_text(' '.join(str(text or '').split()))


def transcript_markdown(title: str, segments: list[dict]) -> str:
    lines = [f'# {title}\n']
    size = len(lines[0].encode())
    for number, segment in enumerate(segments):
        line = f"[{segment['timestamp']}] {segment['text']}\n"
        size += len(line.encode('utf-8', 'replace')) + 1
        if size > MAX_STAGED_BYTES:
            lines.append(f'(Transcript shortened here. {len(segments) - number} more phrases are in Listen.)\n')
            break
        lines.append(line)
    return '\n'.join(lines)


def _given_segments(source: str) -> list[dict]:
    """Segments that Listen already shows, on its own playback clock."""
    raw = sys.stdin.buffer.read(MAX_TRANSCRIPT_BYTES + 1) if source == '-' else _read_private(Path(source))
    if len(raw) > MAX_TRANSCRIPT_BYTES:
        raise ValueError('The transcript is too long.')
    given = json.loads(raw)
    rows = given.get('segments') if isinstance(given, dict) else given
    try:
        return normalize_segments([(s['start_ms'], s['end_ms'], s['text']) for s in rows], 0, 2**53)
    except (KeyError, TypeError):
        raise ValueError('The transcript could not be read.') from None


def stage_transcript_in_assistant(path, title: str, *, segments: list[dict] | None = None,
                                  start_seconds: float = 0, duration_seconds: float | None = None,
                                  home_dir: Path | None = None) -> dict:
    """Leave a private Markdown copy of a transcript in Assistant as an unsent draft."""
    from camera_mcp import _assistant_stage_root, _send_to_assistant

    home = home_dir or Path.home()
    if segments is None:
        segments = transcribe_audio(path, start_seconds=start_seconds, duration_seconds=duration_seconds,
                                    home_dir=home)['segments']
    else:
        with _open_audio(path, home):
            pass
    if not segments:
        raise ValueError('There is no speech to summarize.')
    title = _redact(title)[:200] or _local_path(path).stem
    data = transcript_markdown(title, segments).encode('utf-8', 'replace')
    token = secrets.token_hex(6)
    root = _assistant_stage_root(home)
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    folder = root / f'listen-{token}'
    folder.mkdir(mode=0o700)
    # Assistant removes a copy with this prefix when its draft is discarded.
    staged = folder / f'attach-{token}.md'
    try:
        _write_private(staged, data)
        lines = len(data.splitlines())
        name = f'{title} transcript.md'
        _send_to_assistant({
            'op': 'stage_attachment', 'new_thread': True, 'auto_send': False,
            'prompt': f'Summarize key takeaways and notable timestamps from {title}:',
            'attachment': {
                'id': f'att-{token}', 'kind': 'file', 'file_kind': 'text', 'title': name,
                'label': f'{name} · {lines} lines', 'lines': lines, 'size_bytes': len(data),
                'file_path': str(staged), 'source': 'transcript', 'sha256': hashlib.sha256(data).hexdigest(),
            },
        })
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return {'ok': True, 'staged': True, 'segment_count': len(segments)}


# ============================================================================
# Desktop MCP tools
# ============================================================================

def _schema(properties: dict, required: list[str] | None = None) -> dict:
    return {'type': 'object', 'properties': properties, 'required': required or [], 'additionalProperties': False}


LISTEN_MCP_TOOLS: list[dict] = [
    {
        'name': 'listen_transcribe_media',
        'tier': TIER_READ,
        'description': 'Transcribe a local audio file, downloaded podcast episode or DRM-free audiobook on this '
                       'computer, with timestamps. Without a path, reads the local track open in Listen. The first '
                       'request for an hour of audio can take several minutes. Later ones are immediate. Cannot read '
                       'live radio, streams or the microphone.',
        'inputSchema': _schema({
            'path': {'type': 'string', 'description': 'Audio file path inside allowed folders.'},
            'query': {'type': 'string', 'description': 'Return only phrases containing these words.'},
            'start_seconds': {'type': 'number', 'minimum': 0, 'description': 'Where to start in the file (default 0).'},
            'max_duration_seconds': {
                'type': 'number', 'minimum': 1, 'maximum': MAX_SLICE_SECONDS,
                'description': f'How much audio to read, up to {MAX_SLICE_SECONDS} (default {DEFAULT_SLICE_SECONDS}).'},
        }),
    },
    {
        'name': 'listen_seek_seconds',
        'tier': TIER_DRAFT,
        'description': 'Move Listen to a position in its current track, or open a local audio file at that position. '
                       'Use the start_seconds of a phrase from listen_transcribe_media.',
        'inputSchema': _schema({
            'seconds': {'type': 'number', 'minimum': 0, 'description': 'Playback position in seconds.'},
            'path': {'type': 'string', 'description': 'Audio file path inside allowed folders.'},
        }, ['seconds']),
    },
]


def _run_worker(path: Path, start: float, duration: float, is_locked) -> dict:
    """Transcribe in a child process. A lock or timeout stops it and its cleanup finishes."""
    command = [sys.executable or 'python3', '-B', os.path.abspath(__file__), '--transcribe-stream', str(path),
               '--start-seconds', str(start), '--duration-seconds', str(duration)]
    deadline = time.monotonic() + WORKER_TIMEOUT
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as proc:
        try:
            while True:
                try:
                    out, _ = proc.communicate(timeout=.25)
                    break
                except subprocess.TimeoutExpired:
                    if is_locked():
                        raise PermissionError(LOCKED) from None
                    if time.monotonic() > deadline:
                        raise TimeoutError('This takes too long to transcribe here. Ask for a shorter part.') from None
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.communicate(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
    lines = out.splitlines()
    result = json.loads(lines[-1]) if lines else {}
    if not result.get('ok'):
        raise ListenError(result.get('error') or 'Listen could not finish the transcript. Try again.')
    return result


def _matching(segments: list[dict], query: str) -> list[dict]:
    """Phrases holding the query, or failing that, phrases holding each of its words."""
    def plain(text):
        return ' '.join(re.sub(r'[^\w\s]', '', text.casefold()).split())
    wanted = plain(query)
    if not wanted:
        return []
    texts = [plain(s['text']) for s in segments]
    found = [s for s, text in zip(segments, texts) if wanted in text]
    return found or [s for s, text in zip(segments, texts) if all(word in text for word in wanted.split())]


def _bounded(result: dict) -> dict:
    """Keep whole phrases until the reply reaches its size limit."""
    phrases = result.pop('segments')
    size = len(json.dumps(result, ensure_ascii=False).encode('utf-8', 'replace')) + 200
    kept = []
    for phrase in phrases:
        size += len(json.dumps(phrase, ensure_ascii=False).encode('utf-8', 'replace')) + 2
        if size > MAX_RESULT_BYTES:
            break
        kept.append(phrase)
    return {**result, 'returned_count': len(kept), 'truncated': len(kept) < len(phrases), 'segments': kept}


def _checked(path, check_path) -> Path:
    """Apply the caller's folder rules, which may follow links, to a path that is not one."""
    target = _local_path(path)
    checked = check_path(str(target))
    if target.is_symlink():
        raise ValueError(f'{target.name} is a link. Open the original audio file.')
    return checked


def _transcribe(args: dict, *, home_dir: Path, check_path, get_context, is_locked) -> dict:
    start = _seconds(args.get('start_seconds'), 'start_seconds', 0, MAX_POSITION_SECONDS)
    duration = _seconds(args.get('max_duration_seconds'), 'max_duration_seconds', DEFAULT_SLICE_SECONDS,
                        MAX_SLICE_SECONDS)
    if duration < 1:
        raise ValueError('max_duration_seconds must be at least 1.')
    raw = str(args.get('path') or '').strip()
    playing: dict = {}
    if not raw:
        playing = get_context(LISTEN_BUS) or {}
        raw = str(playing.get('local_path') or '').strip()
        if not raw:
            raise ValueError(REMOTE_REFUSAL if playing.get('title') else
                             'Give the path of an audio file, or open one in Listen first.')
    path = _checked(raw, check_path)
    locked = lambda: is_locked() or session_locked()
    found = lookup_cached_transcript(path, start_seconds=start, duration_seconds=duration, home_dir=home_dir,
                                     is_locked=locked) or _run_worker(path, start, duration, locked)
    segments = found['segments']
    result = {'ok': True, 'cached': found['cached'], 'path': found['path'],
              'start_seconds': start, 'duration_seconds': found['duration_seconds'], 'segment_count': len(segments)}
    if playing.get('title'):
        result['title'] = _redact(playing['title'])
    if found.get('note'):
        result['note'] = found['note']
    query = str(args.get('query') or '').strip()
    if query:
        segments = _matching(segments, query)
        result.update(query=query, match_count=len(segments))
    return _bounded({**result, 'segments': segments})


def _seek(seconds: float, path: Path | None, *, context, perform, launch) -> dict:
    target = str(path) if path else ''
    where = {'seconds': seconds, 'timestamp': timestamp(seconds), 'path': target}
    if context is None:
        launch(['-SeekSeconds', f'{seconds:.3f}', *([target] if target else [])])
        return {'ok': True, **where, 'launched': True}
    result = perform(LISTEN_BUS, 'seek_seconds', {'seconds': seconds, 'path': target})
    if not isinstance(result, dict):
        return {'ok': False, 'error': 'Listen did not respond. Try again.'}
    reply = {key: _redact(value) if isinstance(value, str) and key not in ('path', 'local_path') else value
             for key, value in result.items()}
    return {**where, **reply, 'path': target or str(reply.get('path') or '')}


def dispatch_listen_mcp_tool(name: str, args: dict | None, *, home_dir: Path, check_path, get_context, perform, launch,
                             is_locked=lambda: False) -> dict:
    """Run one Listen tool.

    `check_path(path)` applies the caller's Safe Mode rules and returns a `Path`.
    `get_context(bus)` and `perform(bus, operation, args)` reach the live app and
    return None when it is not running. `launch(argv)` starts Listen.
    """
    if is_locked():
        raise PermissionError(LOCKED)
    args = dict(args or {})
    if name == 'listen_transcribe_media':
        return _transcribe(args, home_dir=home_dir, check_path=check_path, get_context=get_context, is_locked=is_locked)
    if name == 'listen_seek_seconds':
        if args.get('seconds') is None:
            raise ValueError('Give a position in seconds.')
        seconds = _seconds(args['seconds'], 'seconds', 0, MAX_POSITION_SECONDS)
        path = None
        if str(args.get('path') or '').strip():
            path = _checked(args['path'], check_path)
            with _open_audio(path, home_dir, is_locked):
                pass
        return _seek(seconds, path, context=get_context(LISTEN_BUS), perform=perform, launch=launch)
    raise ValueError(f'Unknown Listen tool: {name}')


def _outcome(seconds: float, path: str) -> dict:
    clock = timestamp(seconds)
    return {'label': f'Open at {clock} in Listen', 'action': 'open_listen_timestamp', 'app': 'Listen',
            'seconds': seconds, 'timestamp': clock, 'path': path, 'icon': 'audio'}


def outcomes_for_listen_mcp_tool(name: str, args: dict | None, result: dict) -> list[dict]:
    """One-click follow-ups for a finished call: the position, the best matches or the first phrase."""
    if not isinstance(result, dict) or not result.get('ok'):
        return []
    path = str(result.get('path') or '')
    if name == 'listen_seek_seconds':
        return [_outcome(float(result.get('seconds') or 0), path)]
    if name != 'listen_transcribe_media' or not path:
        return []
    chips: dict[str, dict] = {}
    for segment in result.get('segments') or ():
        chip = _outcome(float(segment['start_seconds']), path)
        chips.setdefault(chip['timestamp'], chip)
        if len(chips) == (3 if result.get('query') else 1):
            break
    return list(chips.values())


def activate_listen_outcome(outcome: dict, *, get_context, perform, launch, home_dir: Path | None = None,
                            is_locked=lambda: False) -> dict:
    """Go to the position behind an `open_listen_timestamp` chip that the person clicked."""
    if is_locked():
        raise RuntimeError(LOCKED)
    if not isinstance(outcome, dict) or outcome.get('action') != 'open_listen_timestamp':
        return {'ok': False, 'error': 'Invalid outcome action.'}
    path = None
    try:
        seconds = _seconds(outcome.get('seconds'), 'seconds', 0, MAX_POSITION_SECONDS)
        if outcome.get('path'):
            with _open_audio(outcome['path'], home_dir, is_locked) as (path, _, _):
                pass
    except FileNotFoundError:
        return {'ok': False, 'error': f"{Path(str(outcome['path'])).name} is no longer at that location."}
    except (OSError, RuntimeError, ValueError) as error:
        return {'ok': False, 'error': str(error)}
    result = _seek(seconds, path, context=get_context(LISTEN_BUS), perform=perform, launch=launch)
    return {**result, 'action': 'open_listen_timestamp'}


# ============================================================================
# Child process for LumenListen
# ============================================================================

def _send(event: dict) -> None:
    print(json.dumps(event), flush=True)


def _stop(*_):
    # Unwinding stops the recognizer and removes the private audio. A second request must not interrupt that.
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise SystemExit(143)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='Transcribe a local audio file on this computer.')
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--transcribe-stream', metavar='AUDIO')
    action.add_argument('--lookup-cached', metavar='AUDIO')
    action.add_argument('--summarize-assistant', metavar='AUDIO')
    parser.add_argument('--start-seconds', type=float, default=0)
    parser.add_argument('--duration-seconds', type=float)
    parser.add_argument('--title', default='')
    parser.add_argument('--transcript-json', metavar='FILE', help='segments to use, or - for standard input')
    options = parser.parse_args(argv)
    part = {'start_seconds': options.start_seconds, 'duration_seconds': options.duration_seconds}
    signal.signal(signal.SIGTERM, _stop)
    # If Listen goes away without saying so, stop as if it had canceled. 1 is PR_SET_PDEATHSIG.
    ctypes.CDLL(None).prctl(1, signal.SIGTERM, 0, 0, 0)
    os.umask(0o077)
    os.nice(max(0, NICE - os.nice(0)))
    try:
        if options.lookup_cached:
            result = lookup_cached_transcript(options.lookup_cached, **part) or {'ok': False, 'cached': False}
        elif options.summarize_assistant:
            given = _given_segments(options.transcript_json) if options.transcript_json else None
            result = stage_transcript_in_assistant(options.summarize_assistant, options.title, segments=given, **part)
        else:
            last = -1

            def report(percent):
                nonlocal last
                if percent > last:
                    last = percent
                    _send({'progress': percent})
            result = transcribe_audio(options.transcribe_stream, report=report, **part)
    except FileNotFoundError:
        result = {'ok': False, 'error': 'The audio is no longer there. Restore it and try again.'}
    except (PermissionError, RuntimeError, ValueError) as error:
        result = {'ok': False, 'error': str(error)}
    except (OSError, subprocess.SubprocessError, KeyError, TypeError):
        result = {'ok': False, 'error': 'Cannot transcribe this audio. Check the file and free space, then try again.'}
    _send(result)
    return 0 if result['ok'] else 1


if __name__ == '__main__':
    sys.exit(main())
