# SPDX-License-Identifier: GPL-2.0-or-later
"""Session-owned llama.cpp worker. Only the model manager may fetch weights."""
from contextlib import contextmanager
from functools import cache
from hashlib import sha256
from http.client import HTTPConnection, HTTPException
import atexit
import base64
from dataclasses import dataclass
from io import BytesIO
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import tempfile
from threading import Event, Lock, Thread, local
import time

import local_backends as backends
import local_ryzen as ryzen
import local_metrics
import local_policy as policy

_RUNTIME = Path('/usr/lib/lumenstep/inference')
if not _RUNTIME.exists() and Path(__file__).parent == Path('/desktop'):
    _RUNTIME = Path('/opt/inference')

_MIB = 1024 * 1024
NOT_INSTALLED = 'Models can’t run on this computer yet. Open System Settings → Actions & AI → On This Device to install what they need, then try again.'
CONTEXT = 4096  # tokens every model and processor gets
SPARE_MIB = 1024  # for that context and the runtime, beside the weights
# The server fills graphics memory with layers first and leaves 768 MiB. A larger image
# projector has no room there, and the server would stop instead of starting.
_PROJECTOR_MIB = 512
SAMPLE = 'Count from 1 to 20 in digits, separated by spaces.'
SAMPLE_LIMIT = 32
_AC, _BATTERY = 300, 60
_idle = _AC
_gate = Lock()
_closed = Event()
_worker = None
_reclaiming = -60.0  # when a worker last stopped
_MAX_TOOL_CALLS = 8
_MAX_TOOL_BYTES = 64 * 1024
_tools = local()


@dataclass(frozen=True)
class Window:
    """The tokens a model works with, and the memory they take beside its weights."""
    tokens: int = CONTEXT
    spare_mib: int = SPARE_MIB


class ToolSession:
    """Tools offered on this thread and the calls returned by its latest answer."""
    def __init__(self, tools):
        self.tools = tools
        # Raw model output: dict(id=str, name=str, arguments=str). Validate before use.
        self.tool_calls = []


@contextmanager
def tool_session(tools=None):
    """Offer OpenAI function tools to requests made by this thread.

    The worker only describes a call. The caller decides whether to run it, so
    nothing here gives the sandbox a socket, a file or a bus.
    """
    previous = getattr(_tools, 'session', None)
    session = ToolSession(list(tools or ()))
    _tools.session = session if session.tools else None
    try:
        yield session
    finally:
        _tools.session = previous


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


def _free_ram(meminfo=Path('/proc/meminfo')):
    """MiB a new program can have. Built-in graphics leave a stopped model's memory in a pool that the
    kernel empties on demand, but does not count as available: 15 GB after Gemma 4 26B."""
    sizes = {name: int(size) for name, size in re.findall(r'^(\w+):\s+(\d+) kB$', _read(meminfo), re.M)}
    if 'MemAvailable' not in sizes:
        return None
    return (sizes['MemAvailable'] + sizes.get('GPUReclaim', 0)) // 1024


def background_available():
    """Leave room for interactive turns, file caches and the desktop."""
    return _idle == _AC and not _gate.locked() and (_free_ram() or 0) >= 1536


def supports_ryzen(key):
    return any(d.available() for d in backends.ryzen_devices(_RUNTIME, key))


def _devices(path):
    return backends.discover(_RUNTIME, path)


@cache
def _cpu():
    return next((line for line in _read(Path('/proc/cpuinfo')).splitlines()
                 if line.startswith(('model name', 'Hardware'))), '')


def fixed_context(path):
    """Whether a processor for this model was only built or checked with CONTEXT."""
    return any(d.backend not in ('cpu', 'vulkan') for d in _devices(path))


def _profile(path, devices, projector=None, window=Window()):
    signature = ('cold-warm-v1', os.uname().machine, os.uname().release, _cpu(),
                 len(os.sched_getaffinity(0)), os.sysconf('SC_PHYS_PAGES'), backends.stamp(path),
                 tuple(d.signature() for d in devices))
    if projector:
        signature += ('vision-v1', backends.stamp(projector))
    if window.tokens != CONTEXT:
        signature += ('context', window.tokens)
    cache = Path(os.environ.get('XDG_CACHE_HOME') or Path.home()/'.cache')
    return cache/'lumenstep/inference'/sha256(repr(signature).encode()).hexdigest()


def processors(path=None):
    # An empty path excludes model-specific NPUs when nothing is installed.
    return [d.label for d in _devices(path or Path())] if _available() else []


def benchmarks(path, *, projector=None, window=Window()):
    devices = _devices(path)
    rows = policy.results(_profile(path, devices, projector, window), devices)
    return [policy.describe(d, rows[d.id]) for d in devices] if rows else []


def speed(path, *, projector=None, window=Window(), main_memory=False):
    """Tokens a second of the quickest processor that Optimize tested, or 0 before a test.

    With main_memory, leave out graphics cards, where a small model is quick and a large one does not fit.
    """
    devices = _devices(path)
    rows = policy.results(_profile(path, devices, projector, window), devices)
    return _quickest(rows, devices, main_memory) if rows else _measured(_speed_name(path, main_memory))


def _quickest(rows, devices, main_memory):
    return max((rows[d.id].get('tokens_per_second', 0) for d in devices
                if not main_memory or backends.main_memory(d)), default=0)


def _speed_name(path, main_memory):
    return f'{"main" if main_memory else "any"}:{path.name}'


def memory_speed():
    """The saved memory speed of this computer in GB/s, or 0 before a measurement."""
    return _measured('memory')


def graphics_memory():
    """Bytes on the largest graphics card that says how much it has."""
    return max(backends.graphics_memory(), _measured('nvidia') if backends.nvidia() else 0)


def measure_hardware():
    """Takes about a second. A busy computer copies slower, so a later run only ever raises the memory speed."""
    _save_measured('memory', max(memory_speed(), local_metrics.memory_speed()))
    if backends.nvidia():
        # NVIDIA's driver has no file for this, so ask through the runtime.
        listed = subprocess.run([_RUNTIME/backends.SERVER, '--list-devices'], capture_output=True, text=True,
                                timeout=20, env={**os.environ, 'LD_LIBRARY_PATH': str(_RUNTIME)})
        _save_measured('nvidia', _nvidia_memory(listed.stdout + listed.stderr))


def _nvidia_memory(listed):
    sizes = re.findall(r'^\s*Vulkan\d+: NVIDIA .*\((\d+) MiB,', listed, re.M)
    return max(map(int, sizes), default=0) << 20


def _measured(name):
    try:
        value = float(policy._private_text(_measurement(name), 32))
        return value if 0 < value < 1e15 else 0
    except ValueError:
        return 0


def _save_measured(name, value):
    path = _measurement(name)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    policy.save(path, f'{value:.1f}')


def _measurement(name):
    signature = ('measured-v1', name, os.uname().machine, _cpu(), os.sysconf('SC_PHYS_PAGES'))
    cache = Path(os.environ.get('XDG_CACHE_HOME') or Path.home()/'.cache')
    return cache/'lumenstep/inference'/sha256(repr(signature).encode()).hexdigest()


def _command(path, directory, device, projector=None, context=CONTEXT, shards=()):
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
    if device.backend == 'hexagon':
        # Debian ships the versioned FastRPC library. The pinned loader opens
        # libcdsprpc.so. Supply that alias only inside this worker.
        args.extend(['--dev-bind', str(backends._HEAP), str(backends._HEAP),
                     '--ro-bind', str(backends._DSP), str(backends._DSP),
                     '--symlink', str(backends._ARM_LIB/'libcdsprpc.so.1'), '/driver/libcdsprpc.so',
                     '--setenv', 'LD_LIBRARY_PATH', '/runtime:/driver',
                     '--setenv', 'ADSP_LIBRARY_PATH', '/runtime'])
    elif device.backend == 'adreno':
        # Point Debian's ICD loader directly at the one system driver. Never
        # expose /etc/OpenCL, a CPU ICD, or the CDSP to the graphics worker.
        args.extend(['--setenv', 'OCL_ICD_VENDORS', str(backends._ARM_LIB/'libOpenCL_adreno.so.1')])
    if device.fastflow:
        return args + ryzen.sandbox(path, device.runtime)
    args.extend(['--ro-bind', str(device.runtime), '/runtime'])
    if shards and len(shards) > 1:
        for shard in shards:
            args.extend(['--ro-bind', str(shard), f'/models/{shard.name}'])
        model_arg = f'/models/{shards[0].name}'
    else:
        args.extend(['--ro-bind', str(path), '/model.gguf'])
        model_arg = '/model.gguf'
    if projector:
        args.extend(['--ro-bind', str(projector), '/projector.gguf'])
    threads = str(max(1, min(6, len(os.sched_getaffinity(0)) // 2)))
    args.extend(['/runtime/' + backends.SERVER, '--model', model_arg, '--host', '/ipc/ai.sock',
                 '--offline', '--no-ui', '--jinja', '--parallel', '1', '--ctx-size', str(context),
                 '--cache-ram', '0', '--no-context-shift', '--reasoning', 'off',
                 '--threads', threads, '--threads-batch', threads, '--threads-http', '2'])
    if projector:
        args.extend(['--mmproj', '/projector.gguf'])
        if device.id == 'cpu' or _weights_mib(projector, None) > _PROJECTOR_MIB:
            args.append('--no-mmproj-offload')
    if device.backend in _OFFLOAD:
        args.extend(['--no-log-prefix', '--log-colors', 'off',
                     '--verbosity', '5' if device.backend == 'hexagon' else '4'])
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


def _add_tool_calls(calls, entries):
    """Merge streamed fragments by index. Return the characters added."""
    if not isinstance(entries, list):
        raise TypeError
    added = 0
    for position, entry in enumerate(entries):
        index = entry.get('index', position)
        if type(index) is not int or index < 0:
            raise ValueError
        if index >= _MAX_TOOL_CALLS:
            continue
        call = calls.setdefault(index, dict(id='', name='', arguments=''))
        function = entry.get('function') or {}
        arguments = function.get('arguments') or ''
        if isinstance(arguments, dict):  # Some services send a decoded object.
            arguments = json.dumps(arguments)
        name, call_id = function.get('name') or '', entry.get('id') or ''
        call['name'] += name
        call['arguments'] += arguments
        call['id'] = call_id or call['id']
        added += len(name) + len(arguments) + len(call_id)
    return added


def read_stream(response, on_text, cancelled, limit=1024, stats=None, context=CONTEXT):
    """Read bounded text deltas. Never forward reasoning or error bodies.

    Tool calls are dropped unless this thread has an active tool_session().
    """
    session = getattr(_tools, 'session', None)
    if session:
        session.tool_calls = []
    calls = {}
    call_size = 0
    called = False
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
            if session:
                session.tool_calls = [calls[index] for index in sorted(calls)]
            if not chunks and not called:
                raise RuntimeError('No text was returned. Try another model.')
            return ''.join(chunks)
        try:
            item = json.loads(data)
            if stats is not None:
                # A delta can contain any number of tokens, including zero.
                timings = item.get('timings')
                usage = item.get('usage')
                if isinstance(timings, dict):
                    prompt, output = timings.get('prompt_n'), timings.get('predicted_n')
                    if (type(prompt) is int and type(output) is int and
                            0 <= prompt <= context and 0 <= output <= min(limit, context - prompt)):
                        stats['context'] = prompt + output
                    speed = timings.get('predicted_per_second')
                    if type(speed) in (int, float) and 0 < speed < 1e6:
                        stats['tokens_per_second'] = speed
                if isinstance(usage, dict):
                    tokens = usage.get('completion_tokens')
                    if type(tokens) is int and 0 < tokens <= limit:
                        stats['tokens'] = tokens
                        prompt = usage.get('prompt_tokens')
                        if type(prompt) is int and 0 <= prompt <= context - tokens:
                            stats['context'] = prompt + tokens
            if item.get('choices') == []:  # Optional usage-only event
                continue
            choice = item['choices'][0]
            if choice.get('finish_reason') == 'length' and limit == 1024:
                raise RuntimeError('The answer reached the model limit. Ask for a shorter reply.')
            delta = choice.get('delta', {})
            if session:
                called = called or choice.get('finish_reason') == 'tool_calls'
                if delta.get('tool_calls'):
                    called = True
                    call_size += _add_tool_calls(calls, delta['tool_calls'])
                    if call_size > _MAX_TOOL_BYTES:
                        raise RuntimeError('The response was too long. Ask for a shorter answer.')
            delta = delta.get('content')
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


# Pinned llama.cpp device descriptions and non-host model buffer names.
_OFFLOAD = {
    'hexagon': (rb'HTP0 \(Hexagon\)', b'HTP0'),
    'adreno': (rb'GPUOpenCL \([^)]*Adreno', b'OpenCL'),
    'openvino': (rb'OPENVINO0 \(GGML_OPENVINO_DEVICE=NPU(?:\.\d+)? \(selected\)', b'OPENVINO0'),
}


class _Offload:
    """Observe one worker's stderr without saving prompts or diagnostic text."""
    def __init__(self, backend):
        description, buffer = _OFFLOAD[backend]
        self.selected = re.compile(rb'llama_prepare_model_devices: using device ' + description)
        self.weights = re.compile(rb'load_tensors:\s+' + buffer + rb' model buffer size\s*=\s*[1-9]\d*\.\d+ MiB')
        self.hexagon = backend == 'hexagon'
        self.ready = Event()
        self.batch = Event()
        self.failed = False

    def observe(self, stream):
        selected = weights = layers = warmed = pending = False
        with stream:
            while line := stream.readline(8192):
                # Some early driver messages predate --no-log-prefix.
                line = re.sub(rb'^(?:\d+\.\d+\.\d+\.\d+ )?[IDWE] ', b'', line)
                if self.hexagon:
                    if line.startswith((b'ggml-hex: HTP0 dspcall : dsp-rsp ', b'ggml-hex: failed to query HTP',
                                        b'ggml-hex: Hexagon arch v')):
                        self.failed = True
                    # One slot, one active request. A late batch from warm-up
                    # or an earlier turn cannot establish work on the next one.
                    if line.startswith(b'slot ') and b'| processing task, is_child = 0' in line:
                        pending = True
                    if re.match(rb'ggml-hex: HTP0 profile-op OPBATCH\|----\|n-ops [1-9]\d*\|.*'
                                rb'\|usec [1-9]\d* cycles [1-9]\d* start ', line):
                        if pending:
                            self.batch.set()
                            pending = False
                        else:
                            warmed = True
                if not self.ready.is_set():
                    selected = selected or self.selected.match(line) is not None
                    weights = weights or self.weights.match(line) is not None
                    layers = layers or bool(re.match(rb'load_tensors: offloaded [1-9]\d*/[1-9]\d* layers to GPU', line))
                    if selected and weights and layers and (not self.hexagon or warmed):
                        self.ready.set()


class _Worker:
    def __init__(self, path, device, cancelled, projector=None, window=Window(), shards=()):
        self.window = window
        self.projector = projector
        self.shards = tuple(shards or ())
        self.path, self.device = path, device
        self.proof = _Offload(device.backend) if device.backend in _OFFLOAD else None
        self.pid = None
        self.profile = None
        self.order = ()
        self.requests = 0
        self.stats = {}
        self.fallback = ''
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
            process = subprocess.Popen(_command(self.path, self.directory.name, self.device, self.projector,
                                                self.window.tokens, self.shards),
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                       stderr=subprocess.PIPE if self.proof else subprocess.DEVNULL,
                                       start_new_session=True,
                                       env={'PATH': '/usr/bin:/bin', 'OMP_NUM_THREADS': '6'})
            self.pid = process.pid
            try:
                if self.proof:
                    Thread(target=self.proof.observe, args=(process.stderr,), daemon=True).start()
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
                    if self.proof:
                        # Drain any final warm-up records queued before /health.
                        return self.proof.ready.wait(.5) and not self.proof.failed
                    if not self.device.fastflow:
                        return True
                    return ryzen.resident(json.loads(response.read(65536)), self.path.stem)
            except (OSError, HTTPException, ValueError):
                pass
            finally:
                conn.close()
        return False

    def complete(self, messages, on_text, limit=1024, grammar=None, reuse=False):
        start = time.monotonic()
        self.stats = dict(start=start, chars=0)

        def delta(text):
            if 'first' not in self.stats:
                self.stats['first'] = time.monotonic() - start
            self.stats['chars'] += len(text)
            on_text(text)

        if self.proof and self.proof.hexagon:
            self.proof.batch.clear()
        answer = self._stream(messages, delta, limit, grammar, reuse)
        if self.proof and self.proof.hexagon and (not self.proof.batch.wait(.5) or self.proof.failed):
            raise RuntimeError('The faster processor did not finish this answer. In System Settings → Actions & AI, choose Optimize for this model, then try again.')
        elapsed = time.monotonic() - start
        self.stats['total'] = elapsed
        if 'tokens' in self.stats and elapsed > 0:
            self.stats.setdefault('tokens_per_second', self.stats['tokens'] / elapsed)
        return answer

    def _stream(self, messages, on_text, limit, grammar, reuse):
        # Nothing arrives while the model reads, and a longer window takes longer to read.
        conn = _Connection(self.socket, max(120 * self.window.tokens // CONTEXT, limit // 12))
        session = getattr(_tools, 'session', None)
        # llama-server rejects a custom grammar together with tools.
        extra = (dict(grammar=grammar) if grammar else
                 dict(tools=session.tools, tool_choice='auto') if session else {})
        try:
            options = dict(messages=messages, stream=True, max_tokens=limit, temperature=0.3)
            if self.device.fastflow:
                options.update(model=ryzen.tag(self.path.stem), chat_template_kwargs={'enable_thinking': False})
            else:
                # The worker still holds the last request. Reading only what follows it keeps a long
                # conversation quick. A measurement reads everything.
                options.update(cache_prompt=reuse, timings_per_token=True, stream_options={'include_usage': True}, **extra)
            body = json.dumps(options).encode()
            conn.request('POST', '/v1/chat/completions', body, {'Content-Type': 'application/json'})
            response = conn.getresponse()
            if response.status in (400, 413):
                error = json.loads(response.read(16384)).get('error', {})
                if response.status == 413 or error.get('type') == 'exceed_context_size_error':
                    raise ContextTooLong('This request does not fit the model. Shorten the message or attachment.')
            if response.status != 200:
                raise RuntimeError('The model on this computer could not answer. Try again.')
            return read_stream(response, on_text, self.cancelled, limit, self.stats, self.window.tokens)
        finally:
            conn.close()


def _available():
    return (os.access(_RUNTIME/backends.SERVER, os.X_OK) and os.access('/usr/bin/bwrap', os.X_OK)
            and bool(os.getenv('XDG_RUNTIME_DIR')))


def status(*, resources=False):
    worker = _worker
    live = worker and not worker.dead.is_set() and not worker.stop.is_set()
    remaining = max(0, round(worker.last + _idle - time.monotonic())) if live and not _gate.locked() else 0
    result = dict(available=_available(), remaining=remaining, window=worker.window.tokens if live else 0,
                  instance=Path(worker.directory.name).name if live else '', loaded=worker.path.name if live else '',
                  device_id=worker.device.id if live else '', device=worker.device.label if live else '',
                  busy=_gate.locked())
    if live and resources:
        result.update(local_metrics.memory(worker.pid), requests=worker.requests)
        if worker.requests:
            result['last_used'] = max(0, int(time.monotonic() - worker.last))
        stats = worker.stats.copy()
        for field in ('tokens_per_second', 'context'):
            if field in stats:
                result[field] = stats[field]
        if 'start' in stats:
            result['streaming'] = 'total' not in stats
            elapsed = stats.get('total', time.monotonic() - stats['start'])
            if elapsed > 0 and stats['chars']:
                result['chars_per_second'] = stats['chars'] / elapsed
        if worker.fallback:
            result['fallback'] = worker.fallback
    return result


def _drop():
    global _worker, _reclaiming
    if _worker:
        _worker.close()
        _worker = None
        _reclaiming = time.monotonic()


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
        raise RuntimeError('Stopped.')


@contextmanager
def _turn(path, cancelled, expected=None, *, projector=None):
    if not _available():
        raise RuntimeError(NOT_INSTALLED)
    if expected is None:
        while not _gate.acquire(timeout=.1):
            _check(cancelled)
    else:
        # Reject before ordinary error cleanup so a replacement survives.
        if not _gate.acquire(blocking=False):
            raise RuntimeError('The model is busy with another request. Try again when it has finished.')
        if status()['instance'] != expected or (expected and (_worker.path != path or _worker.projector != projector)):
            _gate.release()
            raise RuntimeError('Another model was loaded in the meantime. Check the choice and try again.')
    try:
        _check(cancelled)
        for item in (path, projector):
            if item is not None and (not item.is_absolute() or item.is_symlink() or not item.is_file()):
                raise RuntimeError('This model’s file is missing. Download it again in System Settings → Actions & AI.')
        yield
    except ContextTooLong:
        raise  # Rejected before generation. The loaded model can take a shorter request.
    except (OSError, HTTPException, KeyError, IndexError, TypeError, json.JSONDecodeError):
        _drop()
        _check(cancelled)
        raise RuntimeError('The model stopped before it finished. Close apps you are not using to free memory, then try again.') from None
    except Exception:
        _drop()
        raise
    finally:
        if _worker:
            _worker.last = time.monotonic()
            _worker.cancelled = None
        _gate.release()


def _weights_mib(path, projector, shards=()):
    if shards and len(shards) > 1:
        total = sum(s.stat().st_size for s in shards)
    else:
        total = path.stat().st_size
    return (total + (projector.stat().st_size if projector else 0)) // _MIB


def _start(path, device, cancelled, projector, window, shards=()):
    global _worker
    _drop()
    _check(cancelled)
    need = _weights_mib(path, projector, shards) + window.spare_mib
    # The system takes a moment to reclaim the memory of a large model that just stopped.
    deadline = _reclaiming + 3
    while (free := _free_ram()) is not None and free < need and time.monotonic() < deadline:
        time.sleep(.1)
        _check(cancelled)
    if free is not None and free < need:
        raise RuntimeError('There is not enough free memory for this model. Close other apps or choose a smaller model.')
    if device.fastflow and free is not None:
        size = sum(entry[1] for entry in ryzen.BUNDLES[path.stem][2])
        if free < size // _MIB + 1024:
            return False
    _worker = _Worker(path, device, cancelled, projector, window, shards=shards)
    if _worker.ready():
        return True
    _drop()
    _check(cancelled)
    return False


def _prepare(model_path, cancelled, grammar=None, *, projector=None, window=Window(), shards=()):
    # Re-evaluate even a warm worker, after waiting for the preceding turn.
    devices = _devices(model_path)
    profile = _profile(model_path, devices, projector, window)
    rows = policy.results(profile, devices)
    free = _free_ram()
    choices = policy.candidates(devices, rows, policy.preference(model_path.parent),
                                on_ac=_idle == _AC, saver=_idle == 0,
                                pressure=free is not None and free < _weights_mib(model_path, projector, shards) + window.spare_mib + 512,
                                grammar=grammar)
    # Keep a warm fallback while the order is unchanged. A broken driver
    # must not make every turn wait through the same startup timeout.
    order = tuple(d.id for d in choices)
    warm = (_worker and _worker.profile == profile and not _worker.dead.is_set()
            and not _worker.stop.is_set())
    if not (warm and _worker.order == order):
        for device in choices:
            if warm and _worker.device == device:
                break
            warm = False
            if _start(model_path, device, cancelled, projector, window, shards=shards):
                break
        else:
            raise RuntimeError('The model could not be started. Restart the computer and try again, or choose a smaller model.')
        _worker.profile, _worker.order = profile, order
        _worker.fallback = f'{choices[0].label} unavailable' if device != choices[0] else ''


def exercise(path, expected, benchmark, cancelled, *, projector=None, window=Window(), shards=()):
    """Warm an empty slot or measure a single synthetic request on the reviewed worker."""
    with _turn(path, cancelled, expected, projector=projector):
        if not expected:
            _prepare(path, cancelled, projector=projector, window=window, shards=shards)
        _check(cancelled)
        if not benchmark:
            return _worker.device.label
        _worker.deadline = time.monotonic() + 60
        _worker.cancelled = cancelled
        answer = _worker.complete([dict(role='user', content=SAMPLE)], lambda _: None, limit=SAMPLE_LIMIT)
        _check(cancelled)
        if not answer:
            raise RuntimeError('The model returned no text.')
        _worker.requests += 1
        return f"{_worker.device.label} · {len(answer)} characters in {_worker.stats['total']:.2f} s"


def generate(model_path, messages, on_text, cancelled, *, grammar=None, projector=None, limit=1024, window=Window(), shards=()):
    need_llama = bool(grammar or getattr(_tools, 'session', None))
    with _turn(model_path, cancelled, projector=projector):
        _prepare(model_path, cancelled, need_llama, projector=projector, window=window, shards=shards)
        _worker.deadline = time.monotonic() + max(300 * window.tokens // CONTEXT, limit // 8)
        _worker.cancelled = cancelled
        while True:
            _check(cancelled)
            try:
                result = _worker.complete(messages, on_text, limit=limit, grammar=grammar, reuse=True)
                if cancelled():
                    _drop()
                    return ''
                _worker.requests += 1
                return result
            except ContextTooLong:
                # Only a rejected request can be retried. Keep the newest whole
                # exchanges and never shorten the current message or attachment.
                if len(messages) < 3 or [m['role'] for m in messages[:2]] != ['user', 'assistant']:
                    raise
                messages = messages[2:]


def image_content(pixels, prompt):
    """The private socket carries pixels inline, never a path or a remote URL."""
    if not pixels or len(pixels) > 4 * _MIB:
        raise ValueError('Choose a smaller picture or crop.')
    if pixels.startswith(b'\x89PNG\r\n\x1a\n'):
        mime = 'image/png'
    elif pixels.startswith(b'\xff\xd8\xff'):
        mime = 'image/jpeg'
    else:
        raise ValueError('Choose a PNG or JPEG image.')
    data = base64.b64encode(pixels).decode('ascii')
    return [dict(type='image_url', image_url=dict(url=f'data:{mime};base64,{data}')),
            dict(type='text', text=prompt)]


def _vision_sample(color):
    from PIL import Image, ImageDraw
    picture = Image.new('RGB', (384, 384), 'white')
    ImageDraw.Draw(picture).ellipse((30, 30, 354, 354), fill=color)
    out = BytesIO()
    picture.save(out, 'PNG')
    return image_content(out.getvalue(), 'What color is the circle? Give just the color.')


def _trial(path, device, cancelled, projector, window, shards=()):
    """Time one fresh launch and two uncached completions on the same worker."""
    before = local_metrics.energy()
    start = time.monotonic()
    if not _start(path, device, cancelled, projector, window, shards=shards):
        return {}
    row = dict(startup=time.monotonic() - start)
    for phase in ('cold', 'warm'):
        _check(cancelled)
        _worker.deadline = time.monotonic() + 120
        color = 'red' if phase == 'cold' else 'blue'
        prompt = _vision_sample(color) if projector else SAMPLE
        answer = _worker.complete([dict(role='user', content=prompt)], lambda _: None, limit=SAMPLE_LIMIT)
        if projector:
            if not re.search(rf'\b{color}\b', answer, re.I):
                return {}
        elif not all(token in answer for token in '123'):
            return {}
        stats = _worker.stats
        row[phase + '_first'] = stats['first']
        row[phase + '_total'] = stats['total']
    energy = local_metrics.joules(before, local_metrics.energy())
    if energy is not None:
        row['package_j'] = energy
    if 'tokens_per_second' in stats:
        row['tokens_per_second'] = stats['tokens_per_second']
    row.update(local_metrics.memory(_worker.pid))
    return row


def supports_tools_probe(path, *, projector=None, window=Window(), shards=(), cancelled=lambda: False):
    """Send a tiny synthetic request with one tool schema to catch template rejections."""
    probe_tools = [dict(type='function', function=dict(
        name='echo_ping',
        description='Test tool availability.',
        parameters=dict(type='object', properties=dict(text=dict(type='string'))),
    ))]
    try:
        with _turn(path, cancelled, projector=projector):
            _prepare(path, cancelled, grammar=True, projector=projector, window=window, shards=shards)
            _worker.deadline = time.monotonic() + 30
            _worker.cancelled = cancelled
            with tool_session(probe_tools):
                _worker.complete([dict(role='user', content='Say OK.')], lambda _: None, limit=8)
        return True
    except RuntimeError as exc:
        if 'could not answer' in str(exc):
            return False
        return True
    except (OSError, HTTPException, ValueError):
        return True


def optimize(path, progress, cancelled, *, projector=None, window=Window(), shards=()):
    """Compare synthetic requests sequentially, never a user's draft."""
    with _turn(path, cancelled, projector=projector):
        _drop()
        devices = _devices(path)
        profile = _profile(path, devices, projector, window)
        rows = {}
        for index, device in enumerate(devices):
            progress(index / len(devices))
            try:
                rows[device.id] = _trial(path, device, cancelled, projector, window, shards=shards)
            except (OSError, HTTPException, RuntimeError, ValueError):
                _check(cancelled)
                rows[device.id] = {}
            finally:
                _drop()
        _check(cancelled)
        winner = policy.fastest(rows)
        if winner is None:
            # Do not keep authorizing an experimental processor after a failed retest.
            profile.unlink(missing_ok=True)
            raise RuntimeError('The test could not finish on this computer. Close other apps and try again, or choose a smaller model.')
        choice = next(d for d in devices if d.id == winner)
        try:
            profile.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            policy.save(profile, json.dumps(rows, allow_nan=False))
            # A new kernel or driver asks for a new comparison, but must not change what is recommended.
            for main_memory in (False, True):
                _save_measured(_speed_name(path, main_memory), _quickest(rows, devices, main_memory))
        except OSError:
            progress(1.0)
            return f'{choice.label} was fastest. Could not save the result.'
        progress(1.0)
        result = f'Quickest short exchange: {choice.label}.'
        if any(d.fastflow and not rows[d.id] for d in devices):
            result += ' Ryzen AI could not finish the test. Check the driver and model files.'
        return result
