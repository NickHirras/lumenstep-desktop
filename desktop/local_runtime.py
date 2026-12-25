# SPDX-License-Identifier: GPL-2.0-or-later
"""Session-owned llama.cpp worker. Only the model manager may fetch weights."""
from contextlib import contextmanager
from hashlib import sha256
from http.client import HTTPConnection, HTTPException
import atexit
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile
from threading import Event, Lock, Thread
import time

_BIN = 'llama-server'
_RUNTIME = Path('/usr/lib/lumenstep/inference')
if not _RUNTIME.exists() and Path(__file__).parent == Path('/desktop'):
    _RUNTIME = Path('/opt/inference')

_MIB = 1024 * 1024
_AC, _BATTERY = 300, 60
_idle = _AC
_gate = Lock()
_closed = Event()
_worker = None


class ContextTooLong(ValueError):
    """The server rejected the prompt before starting generation."""


def set_power(*, on_ac, saver):
    global _idle
    _idle = 0 if saver else _AC if on_ac else _BATTERY


def _read(path):
    try:
        return path.read_text().strip()
    except OSError:
        return ''


def _free_ram():
    for line in _read(Path('/proc/meminfo')).splitlines():
        if line.startswith('MemAvailable:'):
            return int(line.split()[1]) // 1024
    return None


def _devices():
    """Try discrete memory first. A render node is the only device exposed per trial."""
    devices = []
    for node in Path('/dev/dri').glob('renderD[0-9]*'):
        if not os.access(node, os.R_OK | os.W_OK):
            continue
        sys = Path('/sys/class/drm') / node.name / 'device'
        total = int(_read(sys/'mem_info_vram_total') or 0)
        devices.append((total, node))
    return [node for _, node in sorted(devices, reverse=True)] + [None]


def _profile(path, devices):
    # An update to the runtime, weights, kernel, Mesa or device mapping invalidates the result.
    signature = [os.uname().release, str((_RUNTIME/_BIN).stat().st_mtime_ns),
                 path.name, str(path.stat().st_mtime_ns)]
    for node in devices:
        if node:
            sys = Path('/sys/class/drm') / node.name / 'device'
            signature.extend((node.name, str(sys.resolve()), _read(sys/'vendor'), _read(sys/'device')))
    for lib in sorted(Path('/usr/lib').glob('*-linux-gnu/libvulkan*.so*')):
        try:
            signature.append(str(lib.stat().st_mtime_ns))
        except OSError:
            pass
    cache = Path(os.environ.get('XDG_CACHE_HOME') or Path.home()/'.cache')
    return cache/'lumenstep/inference'/sha256(repr(signature).encode()).hexdigest()


def _label(device):
    if not device:
        return 'CPU'
    cards = (Path('/sys/class/drm') / device.name / 'device/drm').glob('card[0-9]*')
    number = next((p.name[4:] for p in cards if p.name[4:].isdigit()), None)
    return f'GPU {number} · Vulkan' if number else f'Vulkan · {device.name}'


def _command(path, directory, device):
    args = ['/usr/bin/nice', '-n', '15', '/usr/bin/bwrap', '--unshare-all',
            '--die-with-parent', '--cap-drop', 'ALL',
            '--ro-bind', '/usr/lib', '/usr/lib', '--symlink', 'usr/lib', '/lib',
            '--ro-bind-try', '/usr/lib64', '/lib64', '--proc', '/proc', '--dev', '/dev',
            '--tmpfs', '/tmp', '--chdir', '/tmp', '--setenv', 'HOME', '/tmp',
            '--setenv', 'LD_LIBRARY_PATH', '/runtime',
            '--ro-bind', str(_RUNTIME), '/runtime', '--ro-bind', str(path), '/model.gguf',
            '--bind', directory, '/ipc']
    if device:
        args.extend(['--dev-bind', str(device), str(device), '--ro-bind', '/sys', '/sys',
                     '--ro-bind', '/usr/share/vulkan', '/usr/share/vulkan',
                     '--ro-bind-try', '/usr/share/libdrm', '/usr/share/libdrm'])
    threads = str(max(1, min(6, len(os.sched_getaffinity(0)) // 2)))
    args.extend(['/runtime/' + _BIN, '--model', '/model.gguf', '--host', '/ipc/ai.sock',
                 '--offline', '--no-ui', '--parallel', '1', '--ctx-size', '4096',
                 '--cache-ram', '0', '--no-context-shift', '--reasoning', 'off',
                 '--threads', threads, '--threads-batch', threads, '--threads-http', '2'])
    if device:
        args.extend(['--device', 'Vulkan0', '--fit', 'on', '--fit-target', '768'])
    else:
        args.extend(['--device', 'none', '--gpu-layers', '0'])
    return args


class _Connection(HTTPConnection):
    def __init__(self, path, timeout):
        super().__init__('localhost', timeout=timeout)
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.path)


def read_stream(response, on_text, cancelled, limit=1024):
    """Read bounded text deltas only. Never forward reasoning, tool calls or error bodies."""
    chunks = []
    total = 0
    budget = 8 * _MIB
    while not cancelled():
        line = response.readline(65537)
        budget -= len(line)
        if not line or len(line) > 65536 or budget < 0:
            break
        if not line.startswith(b'data:'):
            continue
        data = line[5:].strip()
        if data == b'[DONE]':
            if not chunks:
                raise RuntimeError('No text was returned. Try another model.')
            return ''.join(chunks)
        try:
            item = json.loads(data)
            if item.get('choices') == []:  # Optional usage-only event
                continue
            choice = item['choices'][0]
            if choice.get('finish_reason') == 'length' and limit == 1024:
                raise RuntimeError('The answer reached the model limit. Ask for a shorter reply.')
            delta = choice.get('delta', {}).get('content')
            if delta is None:
                continue
            if not isinstance(delta, str):
                break
        except (ValueError, KeyError, IndexError, TypeError, AttributeError):
            break
        total += len(delta)
        if total > 1024 * 1024:
            raise RuntimeError('The response was too long. Ask for a shorter answer.')
        if delta and not cancelled():
            chunks.append(delta)
            on_text(delta)
    if cancelled():
        return ''
    raise RuntimeError('The service sent an incomplete response. Try again.')


class _Worker:
    def __init__(self, path, device, cancelled):
        self.path, self.device = path, device
        self.directory = tempfile.TemporaryDirectory(dir=os.environ['XDG_RUNTIME_DIR'], prefix='lm-')
        self.socket = self.directory.name + '/ai.sock'
        self.last = time.monotonic()
        self.stop = Event()
        self.dead = Event()
        self.cancelled = cancelled
        self.deadline = self.last + 120
        # Keep the spawning thread alive. Bubblewrap's parent-death signal is
        # tied to the thread that started it, even after a turn finishes.
        self.owner = Thread(target=self._watch, daemon=True)
        self.owner.start()

    def _watch(self):
        try:
            process = subprocess.Popen(_command(self.path, self.directory.name, self.device),
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                       stderr=subprocess.DEVNULL, start_new_session=True,
                                       env={'PATH': '/usr/bin:/bin', 'OMP_NUM_THREADS': '6'})
            try:
                while process.poll() is None and not self.stop.wait(.15):
                    cancel = self.cancelled
                    now = time.monotonic()
                    if _closed.is_set() or (cancel and (cancel() or now >= self.deadline)):
                        break
                    if not cancel and _gate.acquire(blocking=False):
                        try:
                            free = _free_ram()
                            if not self.cancelled and (now - self.last >= _idle or
                                                       (free is not None and free < 768)):
                                self.stop.set()
                        finally:
                            _gate.release()
            finally:
                if process.poll() is None:
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                process.wait()
        except OSError:
            pass
        finally:
            self.dead.set()
            self.directory.cleanup()

    def close(self):
        self.stop.set()
        self.owner.join(timeout=3)

    def ready(self):
        while not self.dead.wait(.1):
            conn = _Connection(self.socket, 2)
            try:
                conn.request('GET', '/health')
                if conn.getresponse().status == 200:
                    return True
            except (OSError, HTTPException):
                pass
            finally:
                conn.close()
        return False

    def complete(self, messages, on_text, limit=1024, grammar=None):
        conn = _Connection(self.socket, 120)
        try:
            body = json.dumps(dict(messages=messages, stream=True, max_tokens=limit,
                                   temperature=0.3, cache_prompt=False,
                                   **({'grammar': grammar} if grammar else {}))).encode()
            conn.request('POST', '/v1/chat/completions', body, {'Content-Type': 'application/json'})
            response = conn.getresponse()
            if response.status in (400, 413):
                error = json.loads(response.read(16384)).get('error', {})
                if response.status == 413 or error.get('type') == 'exceed_context_size_error':
                    raise ContextTooLong('This request does not fit the model. Shorten the message or attachment.')
            if response.status != 200:
                raise RuntimeError('The local model could not answer. Try again.')
            return read_stream(response, on_text, self.cancelled, limit)
        finally:
            conn.close()


def _available():
    return (os.access(_RUNTIME/_BIN, os.X_OK) and os.access('/usr/bin/bwrap', os.X_OK)
            and bool(os.getenv('XDG_RUNTIME_DIR')))


def status():
    worker = _worker
    live = worker and not worker.dead.is_set() and not worker.stop.is_set()
    remaining = max(0, round(worker.last + _idle - time.monotonic())) if live and not _gate.locked() else 0
    return dict(available=_available(), remaining=remaining,
                instance=Path(worker.directory.name).name if live else '', loaded=worker.path.name if live else '',
                device=_label(worker.device) if live else '', busy=_gate.locked())


def _drop():
    global _worker
    if _worker:
        _worker.close()
        _worker = None


def unload(expected=None):
    if not _gate.acquire(blocking=False):
        return False
    try:
        if expected is not None and (not expected or status()['instance'] != expected):
            return False
        _drop()
        return True
    finally:
        _gate.release()


def shutdown():
    _closed.set()
    worker = _worker
    if worker:
        worker.close()


atexit.register(shutdown)


def _check(cancelled):
    if cancelled() or _closed.is_set():
        raise RuntimeError('Local request stopped.')


@contextmanager
def _turn(path, cancelled):
    if not _available():
        raise RuntimeError('Install lumenstep-inference to run models on this computer.')
    while not _gate.acquire(timeout=.1):
        _check(cancelled)
    try:
        _check(cancelled)
        if not path.is_absolute() or path.is_symlink() or not path.is_file():
            raise RuntimeError('Download the model again in Actions & AI.')
        yield
    except (OSError, HTTPException, KeyError, IndexError, TypeError, json.JSONDecodeError):
        _drop()
        _check(cancelled)
        raise RuntimeError('Local inference stopped. Check available memory and try again.') from None
    except Exception:
        _drop()
        raise
    finally:
        if _worker:
            _worker.last = time.monotonic()
            _worker.cancelled = None
        _gate.release()


def _start(path, device, cancelled):
    global _worker
    _drop()
    _check(cancelled)
    free = _free_ram()
    if free is not None and free < path.stat().st_size // _MIB + 1024:
        raise RuntimeError('Too little memory. Close other apps or choose a smaller model.')
    _worker = _Worker(path, device, cancelled)
    if _worker.ready():
        return True
    _drop()
    _check(cancelled)
    return False


def generate(model_path, messages, on_text, cancelled, *, grammar=None):
    with _turn(model_path, cancelled):
        if not (_worker and _worker.path == model_path and not _worker.dead.is_set()
                and not _worker.stop.is_set()):
            devices = _devices()
            saved = _read(_profile(model_path, devices))
            devices.sort(key=lambda device: _label(device) != saved)
            if not any(_start(model_path, device, cancelled) for device in devices):
                raise RuntimeError('Could not start the isolated model. Check Bubblewrap and graphics drivers.')
        _worker.deadline = time.monotonic() + 300
        _worker.cancelled = cancelled
        while True:
            _check(cancelled)
            try:
                result = _worker.complete(messages, on_text, grammar=grammar)
                if cancelled():
                    _drop()
                    return ''
                return result
            except ContextTooLong:
                # Only a rejected request can be retried. Keep the newest whole
                # exchanges and never shorten the current message or attachment.
                if len(messages) < 3 or [m['role'] for m in messages[:2]] != ['user', 'assistant']:
                    raise
                messages = messages[2:]


def optimize(path, progress, cancelled):
    """Compare the same short, synthetic completion sequentially, never a user's draft."""
    deadline = time.monotonic() + 120

    def expired():
        return cancelled() or time.monotonic() >= deadline

    with _turn(path, expired):
        devices = _devices()
        scores = []
        for index, device in enumerate(devices):
            progress(index / len(devices))
            if not _start(path, device, expired):
                continue
            try:
                start = time.monotonic()
                answer = _worker.complete([dict(role='user', content='Count from 1 to 20 in digits, separated by spaces.')],
                                           lambda _: None, limit=24)
                elapsed = time.monotonic() - start
                if '1' in answer and '2' in answer and '3' in answer:
                    scores.append((elapsed, _label(device)))
            except (OSError, HTTPException, RuntimeError):
                _check(cancelled)
            finally:
                _drop()
        _check(expired)
        if not scores:
            raise RuntimeError('No processor completed the test. Try again with a smaller model.')
        choice = min(scores)[1]
        profile = _profile(path, devices)
        profile.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with tempfile.NamedTemporaryFile(dir=profile.parent, mode='w', delete=False) as out:
            out.write(choice)
        os.replace(out.name, profile)
        progress(1.0)
        return f'Optimized for {choice}.'
