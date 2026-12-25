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

import local_backends as backends
import local_ryzen as ryzen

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
    except (OSError, UnicodeError):
        return ''


def _free_ram():
    for line in _read(Path('/proc/meminfo')).splitlines():
        if line.startswith('MemAvailable:'):
            return int(line.split()[1]) // 1024
    return None


def supports_ryzen(key):
    return any(d.available() for d in backends.ryzen_devices(_RUNTIME, key))


def _devices(path):
    return backends.discover(_RUNTIME, path)


def _profile(path, devices):
    signature = (os.uname().machine, os.uname().release, backends.stamp(path),
                 tuple(d.signature() for d in devices))
    cache = Path(os.environ.get('XDG_CACHE_HOME') or Path.home()/'.cache')
    return cache/'lumenstep/inference'/sha256(repr(signature).encode()).hexdigest()


def _command(path, directory, device):
    args = ['/usr/bin/nice', '-n', '15', '/usr/bin/bwrap', '--unshare-all',
            '--die-with-parent', '--cap-drop', 'ALL',
            '--ro-bind', '/usr/lib', '/usr/lib', '--symlink', 'usr/lib', '/lib',
            '--ro-bind-try', '/usr/lib64', '/lib64', '--proc', '/proc', '--dev', '/dev',
            '--tmpfs', '/tmp', '--chdir', '/tmp', '--setenv', 'HOME', '/tmp',
            '--setenv', 'LD_LIBRARY_PATH', '/runtime:/plugin' if device.plugin else '/runtime',
            '--bind', directory, '/ipc']
    if device.plugin:
        args.extend(['--ro-bind', str(device.plugin.parent), '/plugin',
                     '--setenv', 'GGML_BACKEND_PATH', '/plugin/' + device.plugin.name])
    if device.node is not None:
        args.extend(['--dev-bind', str(device.node), str(device.node)])
    for resource in device.resources:
        args.extend(['--ro-bind-try', str(resource), str(resource)])
    for name, value in device.env:
        args.extend(['--setenv', name, value])
    if device.fastflow:
        return args + ryzen.sandbox(path, device.runtime)
    args.extend(['--ro-bind', str(device.runtime), '/runtime', '--ro-bind', str(path), '/model.gguf'])
    threads = str(max(1, min(6, len(os.sched_getaffinity(0)) // 2)))
    args.extend(['/runtime/' + backends.SERVER, '--model', '/model.gguf', '--host', '/ipc/ai.sock',
                 '--offline', '--no-ui', '--parallel', '1', '--ctx-size', '4096',
                 '--cache-ram', '0', '--no-context-shift', '--reasoning', 'off',
                 '--threads', threads, '--threads-batch', threads, '--threads-http', '2'])
    args.extend(device.options)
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
        self.grammar_only = False
        self.directory = tempfile.TemporaryDirectory(dir=os.environ['XDG_RUNTIME_DIR'], prefix='lm-')
        self.socket = self.directory.name + '/ai.sock'
        self.last = time.monotonic()
        self.stop = Event()
        self.dead = Event()
        self.cancelled = cancelled
        self.deadline = self.last + device.startup_seconds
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
                conn.request('GET', '/api/ps' if self.device.fastflow else '/health')
                response = conn.getresponse()
                if response.status == 200:
                    if not self.device.fastflow:
                        return True
                    return ryzen.resident(json.loads(response.read(65536)), self.path.stem)
            except (OSError, HTTPException, ValueError):
                pass
            finally:
                conn.close()
        return False

    def complete(self, messages, on_text, limit=1024, grammar=None):
        conn = _Connection(self.socket, 120)
        try:
            options = dict(messages=messages, stream=True, max_tokens=limit, temperature=0.3)
            if self.device.fastflow:
                options.update(model=ryzen.tag(self.path.stem), chat_template_kwargs={'enable_thinking': False})
            else:
                options['cache_prompt'] = False
                if grammar:
                    options['grammar'] = grammar
            body = json.dumps(options).encode()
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
    return (os.access(_RUNTIME/backends.SERVER, os.X_OK) and os.access('/usr/bin/bwrap', os.X_OK)
            and bool(os.getenv('XDG_RUNTIME_DIR')))


def status():
    worker = _worker
    live = worker and not worker.dead.is_set() and not worker.stop.is_set()
    remaining = max(0, round(worker.last + _idle - time.monotonic())) if live and not _gate.locked() else 0
    return dict(available=_available(), remaining=remaining,
                instance=Path(worker.directory.name).name if live else '', loaded=worker.path.name if live else '',
                device_id=worker.device.id if live else '', device=worker.device.label if live else '',
                busy=_gate.locked())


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
    if device.fastflow and free is not None:
        size = sum(entry[1] for entry in ryzen.BUNDLES[path.stem][2])
        if free < size // _MIB + 1024:
            return False
    _worker = _Worker(path, device, cancelled)
    if _worker.ready():
        return True
    _drop()
    _check(cancelled)
    return False


def generate(model_path, messages, on_text, cancelled, *, grammar=None):
    with _turn(model_path, cancelled):
        if not (_worker and _worker.path == model_path and not _worker.dead.is_set()
                and not _worker.stop.is_set() and not (grammar and _worker.device.fastflow)
                and not (_worker.grammar_only and not grammar)):
            devices = _devices(model_path)
            saved = _read(_profile(model_path, devices))
            # An untested NPU can take minutes to compile. Only use it after
            # Optimize has completed a real trial and chosen it for this model.
            devices = [d for d in devices if not d.requires_optimization or d.id == saved]
            # Keep llama.cpp's constrained decoding for console plans. Never
            # silently drop a requested grammar or keep its fallback for chat.
            grammar_only = bool(grammar and any(d.fastflow for d in devices))
            if grammar_only:
                devices = [d for d in devices if not d.fastflow]
            devices.sort(key=lambda device: device.id != saved)
            if not any(_start(model_path, device, cancelled) for device in devices):
                raise RuntimeError('Could not start the isolated model. Check Bubblewrap and graphics drivers.')
            _worker.grammar_only = grammar_only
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
    # The worker enforces a separate startup budget for each processor.
    # A slow compiler must not consume the time reserved for Vulkan or CPU.
    with _turn(path, cancelled):
        devices = _devices(path)
        scores = []
        for index, device in enumerate(devices):
            progress(index / len(devices))
            if not _start(path, device, cancelled):
                continue
            try:
                start = time.monotonic()
                _worker.deadline = start + 120
                answer = _worker.complete([dict(role='user', content='Count from 1 to 20 in digits, separated by spaces.')],
                                           lambda _: None, limit=24)
                elapsed = time.monotonic() - start
                if '1' in answer and '2' in answer and '3' in answer:
                    scores.append((elapsed, device))
            except (OSError, HTTPException, RuntimeError):
                _check(cancelled)
            finally:
                _drop()
        _check(cancelled)
        if not scores:
            raise RuntimeError('No processor completed the test. Try again with a smaller model.')
        choice = min(scores, key=lambda entry: entry[0])[1]
        profile = _profile(path, devices)
        try:
            profile.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            with tempfile.TemporaryDirectory(dir=profile.parent) as temp:
                staged = Path(temp)/'device'
                staged.write_text(choice.id)
                os.replace(staged, profile)
        except OSError:
            progress(1.0)
            return f'{choice.label} was fastest. Could not save the result.'
        progress(1.0)
        result = f'Optimized for {choice.label}.'
        if any(d.fastflow for d in devices) and not any(d.fastflow for _, d in scores):
            result += ' Ryzen AI could not finish the test. Check the driver and model files.'
        return result
