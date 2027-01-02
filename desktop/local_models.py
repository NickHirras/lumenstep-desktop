# SPDX-License-Identifier: GPL-2.0-or-later
"""Per-user inference models and explicitly connected, externally managed services.

Discovery only reads local metadata. Downloading, probing a service and sending
a prompt are separate actions. A local turn can never select an HTTP service.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import socket
import stat
import subprocess
import threading
import time
import urllib.request

import local_policy as policy
import local_runtime
import local_ryzen as ryzen


@dataclass(frozen=True)
class Artifact:
    name: str
    source: str
    size: int
    digest: str


@dataclass(frozen=True)
class Model(Artifact):
    # A nonempty terms URL triggers the Gemma terms review in Settings.
    terms: str = ''
    projector: Artifact | None = None
    context_mib: int = 0  # memory for each 1,024 tokens of context. 0 keeps the smallest window.
    longest: int = local_runtime.CONTEXT  # more than this takes too long to read before an answer starts
    tools: bool = True  # can use desktop tools and folders

    @property
    def total_size(self):
        return self.size + (self.projector.size if self.projector else 0)


# Pinned Hugging Face commit, LFS object size and SHA-256. Never run code from a repository.
_GEMMA = 'https://ai.google.dev/gemma/terms'
_GEMMA4_12B = 'ggml-org/gemma-4-12B-it-GGUF/resolve/501d13dba70e3c02b1b12c78fd9e6b08ad413960/'
_GEMMA4_26B = 'ggml-org/gemma-4-26B-A4B-it-GGUF/resolve/1ca99aae748b4b01f609fa51eb23682ee5f00b85/'
_SMOLVLM = ('ggml-org/SmolVLM-500M-Instruct-GGUF/resolve/'
            '72e986006ef53e37cdd3f6d4241c90b0f01df376/')
CATALOG = {
    'qwen3-0.6b': Model('Qwen 3 · 0.6B',
        'Qwen/Qwen3-0.6B-GGUF/resolve/23749fefcc72300e3a2ad315e1317431b06b590a/Qwen3-0.6B-Q8_0.gguf',
        639446688, '9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031'),
    'qwen3-1.7b': Model('Qwen 3 · 1.7B',
        'Qwen/Qwen3-1.7B-GGUF/resolve/90862c4b9d2787eaed51d12237eafdfe7c5f6077/Qwen3-1.7B-Q8_0.gguf',
        1834426016, '061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a'),
    'qwen3-4b': Model('Qwen 3 · 4B',
        'Qwen/Qwen3-4B-GGUF/resolve/bc640142c66e1fdd12af0bd68f40445458f3869b/Qwen3-4B-Q4_K_M.gguf',
        2497280256, '7485fe6f11af29433bc51cab58009521f205840f5b4ae3a32fa7f92e8534fdf5',
        context_mib=144, longest=16384),
    'gemma3-1b': Model('Gemma 3 · 1B',
        'ggml-org/gemma-3-1b-it-GGUF/resolve/f9c28bcd85737ffc5aef028638d3341d49869c27/gemma-3-1b-it-Q4_K_M.gguf',
        806058240, '8ccc5cd1f1b3602548715ae25a66ed73fd5dc68a210412eea643eb20eb75a135', _GEMMA),
    'gemma3-4b': Model('Gemma 3 · 4B',
        'ggml-org/gemma-3-4b-it-GGUF/resolve/d0976223747697cb51e056d85c532013931fe52e/gemma-3-4b-it-Q4_K_M.gguf',
        2489757856, '882e8d2db44dc554fb0ea5077cb7e4bc49e7342a1f0da57901c0802ea21a0863', _GEMMA),
    'gemma4-12b': Model('Gemma 4 · 12B',
        _GEMMA4_12B + 'gemma-4-12B-it-Q4_0.gguf',
        7219673216, '3712b9bd32cae83a22f67ee7a4466d8d7a4f21646ac8a07d19bf9418e8767a70',
        projector=Artifact('Gemma 4 · 12B image projector', _GEMMA4_12B + 'mmproj-gemma-4-12B-it-Q8_0.gguf',
                           158987648, '6b1088334bda27d7f293dcf426c0efaf1f1f20b65415ea354b695dbed9a0d65d'),
        context_mib=64, longest=8192),
    'gemma4-26b': Model('Gemma 4 · 26B A4B',
        _GEMMA4_26B + 'gemma-4-26B-A4B-it-Q4_0.gguf',
        14618145824, 'd208665ab1cd3a69f7a9a4bc59430e8448c8093d9b06334f566ac59d6d504a03',
        projector=Artifact('Gemma 4 · 26B A4B image projector', _GEMMA4_26B + 'mmproj-gemma-4-26B-A4B-it-Q8_0.gguf',
                           806408320, 'cc4e855736da450bf1e162d8cccfe0ad685727d0c9e04ef7dd8d884f3121039b'),
        context_mib=40, longest=16384),
    'smolvlm-500m': Model('SmolVLM · 500M (vision)',
        _SMOLVLM + 'SmolVLM-500M-Instruct-Q8_0.gguf',
        436806912, '9d4612de6a42214499e301494a3ecc2be0abdd9de44e663bda63f1152fad1bf4',
        projector=Artifact('SmolVLM image projector', _SMOLVLM + 'mmproj-SmolVLM-500M-Instruct-Q8_0.gguf',
                           108783360, 'd1eb8b6b23979205fdf63703ed10f788131a3f812c7b1f72e0119d5d81295150'),
        tools=False),
}
PACKAGE = 'lumenstep-inference'   # what Store installs to run any of them
SERVICES = {
    'ollama': ('Ollama', 11434),
    'snap-gemma3': ('Gemma 3 (Snap)', 8328),
    'snap-qwen3': ('Qwen 3 (Snap)', 8338),
}

_lock = threading.RLock()
_active = ''
_progress = 0.0
_status = ''
_stop = threading.Event()
_connecting = set()
_in_use = {}
_verified = {}
_trial = {}
TRIAL_SECONDS = 60
_TEST_ABOVE = 5_000_000_000  # bytes. A larger model is tested as soon as it is downloaded.


def _root():
    base = Path(os.getenv('XDG_DATA_HOME') or Path.home() / '.local/share')
    if not base.is_absolute():
        base = Path.home() / '.local/share'
    return base / 'lumenstep/models'


def _ensure_root():
    root = _root()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
        raise ValueError('The folder for models can be changed by other people, so nothing was saved there. Make lumenstep/models in your data folder writable only by you.')
    return root


def _file(key):
    return _root() / (key + '.gguf')


def supports_vision(model: str) -> bool:
    spec = CATALOG.get(model)
    return spec is not None and spec.projector is not None


def _projector(key: str) -> Path:
    if not supports_vision(key):
        raise ValueError('Choose a model that supports images.')
    return _file(key + '-mmproj')


def _files(key):
    spec = CATALOG[key]
    yield _file(key), spec
    if spec.projector is not None:
        yield _projector(key), spec.projector


def _window(key):
    """The longest context that leaves this computer 6 GiB beside the model.

    It follows installed memory, so a conversation keeps its length while other apps come and go.
    """
    spec = CATALOG[key]
    ram, _ = _capacity()
    for tokens in (16384, 8192):
        spare = local_runtime.SPARE_MIB + spec.context_mib * (tokens - local_runtime.CONTEXT) // 1024
        if (spec.context_mib and tokens <= spec.longest and ram >= spec.total_size + (spare << 20) + (6 << 30)
                and not local_runtime.fixed_context(_file(key))):
            return local_runtime.Window(tokens, spare)
    return local_runtime.Window()


def context(provider, model):
    """Tokens for a request and its answer. A connected service may have no more than the smallest window."""
    return _window(model).tokens if provider == 'local' and model in CATALOG else local_runtime.CONTEXT


def _runtime_options(key):
    options = {'window': window} if (window := _window(key)) != local_runtime.Window() else {}
    if supports_vision(key):
        options['projector'] = _projector(key)
    return options


def _fingerprint(path):
    try:
        info = path.lstat()
        if (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1
                and not info.st_mode & 0o022):
            return info.st_size, info.st_dev, info.st_ino, info.st_mtime_ns, info.st_ctime_ns
    except OSError:
        pass
    return None


def _model_fingerprint(key):
    # The console reviews and loads the same set of files as Settings.
    identities = []
    for path, spec in _files(key):
        info = _fingerprint(path)
        if not info or info[0] != spec.size:
            return None
        identities.extend(info)
    return tuple(identities)


def _installed(key):
    return _model_fingerprint(key) is not None


def _companion(item):
    key = item.removeprefix('ryzen-')
    return key if key != item and key in ryzen.BUNDLES and key in CATALOG else ''


def _title(item):
    base = _companion(item)
    return 'Ryzen AI · ' + CATALOG[base].name if base else CATALOG[item].name


def _companion_row(key, installed):
    files = list(ryzen.files(_root(), key))
    usable = installed and local_runtime.supports_ryzen(key)
    # Keep orphaned and partial files removable after a hardware or package change.
    present = any(p.exists() or p.with_suffix('.part').exists() for p, *_ in files)
    if not usable and not present:
        return None
    complete = all((info := _fingerprint(p)) and info[0] == size for p, _, _, size, _ in files)
    item = 'ryzen-' + key
    return dict(id=item, name=_title(item), terms='', recommended=False, companion=True,
                unavailable=not usable, installed=complete, partial=present and not complete,
                detail='FastFlowLM · Apache 2.0' if usable else 'Needs the original model, a Ryzen AI processor and lumenstep-inference-ryzen',
                size=f'{sum(f[3] for f in files) / 1e9:.2f} GB')


def _capacity():
    ram = os.sysconf('SC_PHYS_PAGES') * os.sysconf('SC_PAGE_SIZE')
    return ram, len(os.sched_getaffinity(0))


# The choice for a computer with at least this much memory and this many threads, best first.
_RECOMMENDED = (('gemma4-26b', 28, 8), ('qwen3-4b', 10, 6), ('qwen3-1.7b', 6, 4), ('qwen3-0.6b', 0, 0))
_LARGE = 'gemma4-26b'
_PEER = 'qwen3-4b'  # reads about as much memory for each word as the large one, so it predicts its speed
SLOW = 10  # tokens a second. Below this an answer is a wait.
_PEER_SPEED = 20  # the large model ran at 0.65 to 1.0 times the speed of its peer
# GB/s from local_metrics.memory_speed(). An M1 Pro copies at 105 and answers at 25 tokens a second
# on the processor alone. A Ryzen 6950H copies at 45 and answers at 9.5.
_FAST_MEMORY = 80
_measuring = False


def _speed(key, **options):
    """Tokens a second measured by Optimize on this computer, or 0."""
    if 'LUMEN_PERSONAL' not in os.environ or key not in CATALOG or not _installed(key):
        return 0
    return local_runtime.speed(_file(key), **_runtime_options(key), **options)


def _large_enough(ram, threads):
    _, gib, cores = _RECOMMENDED[0]
    return ram >= gib << 30 and threads >= cores


def _expect_quick_large():
    """Whether something shows that the large model will be quick here. Without it, do not recommend 15 GB."""
    spec = CATALOG[_LARGE]
    return (_speed(_PEER, main_memory=True) >= _PEER_SPEED or local_runtime.memory_speed() >= _FAST_MEMORY
            or local_runtime.graphics_memory() >= spec.size + (_window(_LARGE).spare_mib << 20))


def _suitable():
    # Stable across power changes and load spikes so the default never drifts.
    ram, threads = _capacity()
    keys = []
    for key, gib, cores in _RECOMMENDED:
        if ram < gib << 30 or threads < cores:
            continue
        measured = _speed(key)
        if not (measured >= SLOW if measured else key != _LARGE or key in CATALOG and _expect_quick_large()):
            continue
        keys.append(key)
    return keys or [_RECOMMENDED[-1][0]]


def _recommendation():
    return _suitable()[0]


def measure(changed=lambda: None):
    """Learn once what this computer's memory and graphics card can do, off the main loop. Only the large model asks."""
    global _measuring
    if (_measuring or 'LUMEN_PERSONAL' not in os.environ or not _large_enough(*_capacity())
            or _expect_quick_large()):
        return
    _measuring = True  # once a session, so a computer that was busy gets another chance later

    def run():
        try:
            local_runtime.measure_hardware()
        except (OSError, MemoryError, subprocess.SubprocessError):
            return
        changed()

    threading.Thread(target=run, daemon=True).start()


def _guidance(spec, preferred, ram, threads, spare_mib=local_runtime.SPARE_MIB, speed=0):
    # Match the launch guard: weights plus room for context and the runtime.
    size = spec.total_size
    need = size + (spare_mib << 20)
    memory = f'Allow about {need / 1e9:.1f} GB of memory.'
    if ram < need + (1 << 30):
        fit, detail = 'Demanding', 'Little room for other apps. It may fail to load.'
    elif 0 < speed < SLOW:
        fit, detail = 'Demanding', f'Slow here, at {speed:.0f} tokens a second. A smaller model will reply sooner.'
    elif size > 2_000_000_000 and (threads < 4 or ram < 6 << 30):
        fit, detail = 'Demanding', 'A smaller model may respond faster on this computer.'
    elif preferred:
        fit = 'Recommended'
        detail = ('Leaves room for other apps on this computer.' if size > 2_000_000_000
                  else 'A lighter choice for this computer’s memory and processor.')
    elif spec.projector:
        fit, detail = 'Compatible', 'Works with text and images.'
        if spec is CATALOG.get(_LARGE) and not speed:
            detail += ' Replies may be slow on this computer.'
            if 'LUMEN_PERSONAL' in os.environ and _PEER in CATALOG and _installed(_PEER) and not _speed(_PEER):
                detail += f' Optimize {CATALOG[_PEER].name} to find out.'
        elif size > 5_000_000_000 and not speed:
            detail += ' Expect slower replies than with 4B models.'
    elif size < 1_000_000_000:
        fit, detail = 'Compatible', 'Small download. Expect quicker replies than with 4B models.'
    else:
        fit, detail = 'Compatible', 'Fits in memory. Larger models can take longer to reply.'
    return dict(fit=fit, guidance=f'{memory} {detail}', recommended=fit == 'Recommended')


def _default():
    path = _root() / 'preferred'
    try:
        info = _fingerprint(path)
        if info and info[0] <= 128:
            preferred = path.read_text().strip()
            if preferred in CATALOG and _installed(preferred):
                return preferred
    except (OSError, ValueError):
        pass
    return next((k for k in (*_suitable(), *CATALOG) if k in CATALOG and _installed(k)), '')


def _valid_id(name):
    return isinstance(name, str) and re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._:/+-]{0,127}', name)


def _services():
    path = _root() / 'services.json'
    try:
        info = _fingerprint(path)
        if not info or info[0] > 131072:
            return {}
        data = json.loads(path.read_text())
        if isinstance(data, dict):
            return {k: names for k, names in data.items() if k in SERVICES
                    and isinstance(names, list) and 0 < len(names) <= 128 and all(map(_valid_id, names))}
    except (OSError, ValueError):
        pass
    return {}


def _save_services(services):
    policy.save(_ensure_root()/'services.json', json.dumps(services))


def monitor(instance=None):
    """Minimal Activity Monitor reply. Recheck the sampled worker on Unload."""
    if 'LUMEN_PERSONAL' not in os.environ:
        return {}
    with _lock:
        if instance is not None:
            if not instance or _in_use or not local_runtime.unload(expected=instance):
                raise ValueError('The model is busy or has changed. Wait a moment, then try again.')
            return {'unloaded': True}
        runtime = local_runtime.status(resources=True)
        fields = ('ram_mib', 'vram_mib', 'tokens_per_second', 'requests', 'last_used', 'fallback')
        for key, spec in CATALOG.items():
            if runtime.get('loaded') == key + '.gguf' and runtime.get('instance'):
                return dict(name=spec.name, device=runtime['device'], busy=bool(runtime['busy'] or _in_use),
                            remaining=runtime['remaining'], instance=runtime['instance'],
                            **{k: runtime[k] for k in fields if k in runtime})
    return {}


def performance():
    return policy.preference(_root()) if 'LUMEN_PERSONAL' in os.environ else 'automatic'


def snapshot():
    allowed = 'LUMEN_PERSONAL' in os.environ
    runtime = local_runtime.status() if allowed else {}
    recommended = _recommendation()
    capacity = _capacity()
    models = []
    for key, spec in CATALOG.items():
        installed = allowed and _installed(key)
        partial = False
        if allowed:
            paths = [p for p, _ in _files(key)]
            candidates = [p.with_suffix('.part') for p in paths]
            if not installed:
                candidates.extend(paths)
            partial = any(p.is_file() or p.is_symlink() for p in candidates)
        benchmarks = []
        if installed and runtime.get('available'):
            benchmarks = local_runtime.benchmarks(_file(key), **_runtime_options(key))
        detail = spec.source.partition('/')[0] + (' · Gemma terms' if spec.terms else ' · Apache 2.0')
        models.append(dict(id=key, name=spec.name, terms=spec.terms,
                           **_guidance(spec, key == recommended, *capacity, _window(key).spare_mib, _speed(key)),
                           benchmarks=benchmarks, detail=detail,
                           size=f'{spec.total_size / 1e9:.2f} GB', installed=installed, partial=partial))
    models.sort(key=lambda row: not row['recommended'])
    if allowed:
        for model in models.copy():
            if model['id'] in ryzen.BUNDLES:
                companion = _companion_row(model['id'], model['installed'])
                if companion:
                    models.append(companion)
    connected = _services() if allowed else {}
    loaded = next((spec.name for key, spec in CATALOG.items() if key + '.gguf' == runtime.get('loaded')), '')
    with _lock:
        services = [dict(id=key, name=name, connected=key in connected,
                         detail='Connecting…' if key in _connecting else
                         f'127.0.0.1:{port} · May use online services')
                    for key, (name, port) in SERVICES.items()]
        return dict(defaultModel=_default() if allowed else '', allowed=allowed, performance=performance(),
                    available=bool(runtime.get('available')), loaded=loaded,
                    device=runtime.get('device', ''), instance=runtime.get('instance', ''),
                    busy=bool(runtime.get('busy')), models=models,
                    services=services, active=_active, progress=_progress, status=_status)


def providers():
    """Never contact a provider to refresh the Assistant or Settings UI."""
    if 'LUMEN_PERSONAL' not in os.environ:
        return []
    rows = []

    def add(pid, name, models, subtitle, **capabilities):
        if models:
            rows.append(dict(id=pid, name=name, protocol='inference', installed=True,
                             authState='signed_in', statusLabel='Ready', summarySubtitle=subtitle,
                             models=models, defaultModel=models[0]['id'], defaultModelLabel=models[0]['label'],
                             defaultEffort='', isCustom=False, **capabilities))

    if local_runtime.status()['available']:
        preferred = _default()
        models = [dict(id=k, label=m.name, efforts=[], context=context('local', k))
                  for k, m in CATALOG.items() if _installed(k)]
        models.sort(key=lambda m: m['id'] != preferred)
        vision = [m['id'] for m in models if supports_vision(m['id'])]
        add('local', 'On This Device', models, 'Offline · Text and images' if vision else 'Offline · Safe Mode tools',
            vision_models=vision, picture_only_models=[k for k in vision if not CATALOG[k].tools])
    for key, names in _services().items():
        add(key, SERVICES[key][0], [dict(id=n, label=n, efforts=[]) for n in names],
            'External service · May send data online')
    return rows


class _Paused(Exception):
    pass


def _verify(path, spec, cancelled):
    fingerprint = _fingerprint(path)
    if not fingerprint or fingerprint[0] != spec.size:
        return False
    if _verified.get(path) == (fingerprint, spec.digest):
        return True
    digest = hashlib.sha256()
    with open(path, 'rb', opener=_no_follow) as source:
        while chunk := source.read(1024 * 1024):
            if cancelled():
                raise _Paused
            digest.update(chunk)
    if digest.hexdigest() != spec.digest or _fingerprint(path) != fingerprint:
        return False
    # Some filesystems report identical timestamps for writes in the same tick.
    # Only cache a verification once the last change predates that window.
    if path.suffix == '.gguf' and fingerprint[-1] < time.time_ns() - 1_000_000_000:
        _verified[path] = fingerprint, spec.digest
    return True


def _verify_model(key, cancelled):
    for path, spec in _files(key):
        if cancelled():
            raise _Paused
        if not _verify(path, spec, cancelled):
            raise ValueError('This model’s file is damaged. Remove the model and download it again.')
    if cancelled():
        raise _Paused


def _no_follow(path, flags):
    return os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)


def _download_file(path, spec, stopped, changed, prior, total):
    global _progress, _status
    root = path.parent
    partial = path.with_suffix('.part')
    if path.is_symlink() or path.exists():
        raise ValueError('An older file is in the way. Choose Remove… for this model, then download it again.')
    info = _fingerprint(partial)
    if not info and (partial.is_symlink() or partial.exists()):
        raise ValueError('The unfinished download can’t be continued. Choose Remove… for this model, then download it again.')
    offset = info[0] if info else 0
    if offset > spec.size:
        partial.unlink()
        offset = 0
    if shutil.disk_usage(root).free < total - prior - offset + (64 << 20):
        raise ValueError('There is not enough free storage for this model. Free some space, then download it again.')
    if stopped.is_set():
        raise _Paused
    if offset < spec.size:
        request = urllib.request.Request('https://huggingface.co/' + spec.source)
        if offset:
            request.add_header('Range', f'bytes={offset}-')
        with urllib.request.urlopen(request, timeout=20) as response:
            if stopped.is_set():
                raise _Paused
            if response.status == 200:
                offset = 0  # The server ignored the range. Start from the beginning.
            elif response.status != 206 or response.headers.get('Content-Range') != (
                    f'bytes {offset}-{spec.size - 1}/{spec.size}'):
                raise ValueError('The download could not continue where it stopped. Choose Resume to try again.')
            last_update = 0
            with open(partial, 'ab' if offset else 'wb', opener=_no_follow) as dest:
                while offset < spec.size:
                    if stopped.is_set():
                        raise _Paused
                    # Read at most one socket buffer before checking Stop again.
                    chunk = response.read1(min(512 * 1024, spec.size - offset))
                    if not chunk:
                        raise ValueError('Download interrupted. Choose Resume to continue.')
                    dest.write(chunk)
                    offset += len(chunk)
                    now = time.monotonic()
                    if now - last_update >= 1:
                        with _lock:
                            _progress = (prior + offset) / total
                        changed()
                        last_update = now
                dest.flush()
                os.fsync(dest.fileno())
    with _lock:
        _progress, _status = (prior + spec.size) / total, f'Checking {spec.name}…'
    changed()
    if not _verify(partial, spec, stopped.is_set):
        partial.unlink(missing_ok=True)
        raise ValueError('The download arrived damaged and was discarded. Download the model again.')
    with _lock:
        if stopped.is_set():
            raise _Paused
        partial.replace(path)


def _download(key, stopped, changed):
    global _progress, _status
    root = _ensure_root()
    base = _companion(key)
    if base:
        entries = [(path, Artifact(_title(key), source, size, digest))
                   for path, _, source, size, digest in ryzen.files(root, base)]
    else:
        entries = list(_files(key))
    if base or supports_vision(key):
        total = sum(spec.size for _, spec in entries)
        prior = 0
        for path, spec in entries:
            if stopped.is_set():
                raise _Paused
            if not _verify(path, spec, stopped.is_set):
                with _lock:
                    _status = f'Downloading {spec.name}…'
                    _progress = prior / total
                changed()
                _download_file(path, spec, stopped, changed, prior, total)
            prior += spec.size
    else:
        path, spec = entries[0]
        _download_file(path, spec, stopped, changed, 0, spec.size)
    with _lock:
        _progress = 1.0
        _status = (f'Ryzen AI files are ready. Choose Optimize for {CATALOG[base].name}.' if base
                   else f'{_title(key)} is ready in Assistant.')


def _discover(key):
    # HTTPConnection never follows redirects or reads proxy settings.
    conn = http.client.HTTPConnection('127.0.0.1', SERVICES[key][1], timeout=5)
    try:
        conn.request('GET', '/v1/models')
        response = conn.getresponse()
        data = json.loads(response.read(512 * 1024)) if response.status == 200 else {}
        rows = data.get('data') if isinstance(data, dict) else None
        if isinstance(rows, list):
            names = [m['id'] for m in rows if isinstance(m, dict) and _valid_id(m.get('id'))]
            if names:
                return list(dict.fromkeys(names))[:128]
    except (ValueError, OSError, RecursionError, http.client.HTTPException):
        pass
    finally:
        conn.close()
    raise ValueError(f'No models found. Check that {SERVICES[key][0]} is running and has a model.')


def _optimize(key, stopped, changed):
    global _status
    path = _file(key)

    def progress(fraction):
        global _progress
        with _lock:
            _progress = max(0.0, min(1.0, fraction))
        changed()

    _verify_model(key, stopped.is_set)
    summary = local_runtime.optimize(path, progress, stopped.is_set, **_runtime_options(key))
    if stopped.is_set():
        raise _Paused
    with _lock:
        _status = summary


def _test_download(key, stopped, changed):
    """Find the best processor for a model that just arrived. The download stands whatever happens."""
    global _progress, _status
    with _lock:
        ready = _status
        _progress, _status = 0.0, f'Testing {_title(key)} on this computer…'
    changed()
    try:
        _optimize(key, stopped, changed)
        result = _status
    except _Paused:
        result = 'The speed test was stopped.'
    except (ValueError, RuntimeError, OSError):
        result = 'The speed test did not finish' + ('.' if stopped.is_set() else '. Choose Optimize to try again.')
    with _lock:
        _status = f'{ready} {result}'


def _job(command, key, stopped, changed):
    global _status, _active
    try:
        if command == 'install':
            _download(key, stopped, changed)
            # For a large model the right processor matters most and is hardest to guess: a small graphics
            # card can be half as fast as the graphics built into the processor.
            if not _companion(key) and CATALOG[key].total_size > _TEST_ABOVE:
                _test_download(key, stopped, changed)
        elif command == 'optimize':
            _optimize(key, stopped, changed)
        else:
            names = _discover(key)
            with _lock:
                _save_services({**_services(), key: names})
                _status = f'{SERVICES[key][0]} connected.'
    except _Paused:
        with _lock:
            _status = ('Download stopped. Choose Resume to continue.' if command == 'install'
                       else 'Optimization stopped.')
    except (ValueError, RuntimeError) as exc:
        with _lock:
            _status = str(exc)
    except (OSError, http.client.HTTPException):
        with _lock:
            _status = 'The download or connection failed. Check your internet connection and free storage, then try again.'
    finally:
        with _lock:
            if command in ('install', 'optimize'):
                _active = ''
            else:
                _connecting.discard(key)
        changed()


def action(command, item_id, changed=lambda: None):
    """Accept only a known catalog or service ID from the Settings bridge."""
    global _active, _stop, _progress, _status
    with _lock:
        try:
            if 'LUMEN_PERSONAL' not in os.environ:
                raise ValueError('Models are not available in Preview.')
            if not isinstance(item_id, str):
                raise ValueError('Choose a model or service.')
            base = _companion(item_id)
            if base and command not in ('install', 'cancel', 'remove'):
                raise ValueError('Choose the original model to optimize or set a default.')
            if command in ('connect', 'disconnect') and item_id in SERVICES:
                if item_id in _connecting:
                    raise ValueError('Still connecting to this service. Wait a moment, then try again.')
                if command == 'disconnect':
                    services = _services()
                    services.pop(item_id, None)
                    _save_services(services)
                    _status = f'{SERVICES[item_id][0]} disconnected.'
                else:
                    _connecting.add(item_id)
                    _status = f'Connecting to {SERVICES[item_id][0]}…'
            elif command == 'performance':
                if item_id not in policy.MODES:
                    raise ValueError('Choose a local model performance setting.')
                policy.save(_ensure_root()/'performance', item_id)
                _status = 'Saved. The next request uses it.'
            elif command == 'unload':
                monitor(item_id)
                _status = 'The model no longer uses memory.'
            elif not base and item_id not in CATALOG:
                raise ValueError('Choose a model.')
            elif command == 'default':
                if not _installed(item_id):
                    raise ValueError('Download the model first.')
                policy.save(_ensure_root()/'preferred', item_id)
                _status = f'{CATALOG[item_id].name} is the default on this device.'
            elif command == 'cancel' and item_id == _active:
                _stop.set()
                _status = 'Stopping…'
            elif command in ('install', 'optimize'):
                if _active:
                    raise ValueError('Another model is being downloaded or tested. Wait for it to finish, or cancel it.')
                if not local_runtime.status()['available']:
                    raise ValueError(local_runtime.NOT_INSTALLED)
                if base and not (_installed(base) and local_runtime.supports_ryzen(base)):
                    raise ValueError('This download needs the original model, a Ryzen AI processor and lumenstep-inference-ryzen. Install what is missing first.')
                if command == 'optimize' and not _installed(item_id):
                    raise ValueError('Download the model first.')
                _active, _progress, _stop = item_id, 0.0, threading.Event()
                _status = ('Optimizing ' if command == 'optimize' else 'Downloading ') + _title(item_id) + '…'
            elif command == 'remove':
                key = base or item_id
                path = _file(key)
                if key in (_active, _companion(_active)) or key in _in_use:
                    raise ValueError('This model is in use. Cancel its download or test, or wait for the answer, then remove it.')
                runtime = local_runtime.status()
                if runtime['loaded'] == path.name and not local_runtime.unload(expected=runtime['instance']):
                    raise ValueError('This model is answering. Wait for it to finish, then remove it.')
                _ensure_root()
                targets = (p for p, *_ in ryzen.files(_root(), base)) if base else (p for p, _ in _files(key))
                for target in targets:
                    target.unlink(missing_ok=True)
                    target.with_suffix('.part').unlink(missing_ok=True)
                    _verified.pop(target, None)
                _status = f'{_title(item_id)} removed.'
            else:
                raise ValueError('This model or service has changed. Look at it again, then choose.')
            if command in ('install', 'connect', 'optimize'):
                threading.Thread(target=_job, args=(command, item_id, _stop, changed), daemon=True).start()
        except ValueError as exc:
            _status = str(exc)
        except OSError:
            _status = 'The change could not be saved. Check that there is free storage, then try again.'
    changed()


def dashboard():
    """Local metadata only. Keep file identities inside the shell."""
    if 'LUMEN_PERSONAL' not in os.environ:
        return {}
    runtime = local_runtime.status(resources=True)
    installed = {}
    for key in CATALOG:
        info = _model_fingerprint(key)
        if info:
            installed[key] = info
    with _lock:
        trial = _trial.copy()
        if trial.get('running') and _stop.is_set():
            trial.update(stopping=True, status='Stopping…')
        return dict(runtime=runtime, default=_default(), installed=installed, performance=performance(),
                    busy=bool(_active or _in_use or runtime['busy']), trial=trial)


def _exercise(command, key, fingerprint, instance, stop, changed):
    global _active, _status
    deadline = time.monotonic() + TRIAL_SECONDS

    def cancelled():
        return stop.is_set() or time.monotonic() >= deadline

    message = 'Could not run the model. Check storage and memory.'
    try:
        path = _file(key)
        try:
            _verify_model(key, cancelled)
        except ValueError as exc:
            raise ValueError('This model’s file is damaged. In System Settings → Actions & AI, remove it and download it again.') from exc
        if _model_fingerprint(key) != fingerprint:
            raise ValueError('This model has changed since it was chosen. Choose it again.')
        if cancelled():
            raise _Paused
        result = local_runtime.exercise(path, instance, command == 'benchmark', cancelled, **_runtime_options(key))
        message = ('Loaded · ' if command == 'load' else 'Benchmark · ') + result
    except _Paused:
        pass
    except (RuntimeError, ValueError) as exc:
        message = str(exc)
    except OSError:
        pass
    finally:
        with _lock:
            if cancelled():
                message = 'Stopped.' if stop.is_set() else 'Time limit reached. Try a smaller model.'
            _status = _title(key) + ' · ' + message
            _trial.update(running=False, status=_status)
            _active = ''
        changed()


def start_trial(command, key, fingerprint, instance, changed):
    """Share Settings' single job slot, cancellation and Live Activities."""
    global _active, _stop, _progress, _status, _trial
    with _lock:
        runtime = local_runtime.status()
        if ('LUMEN_PERSONAL' not in os.environ or command not in ('load', 'benchmark')
                or key not in CATALOG or not fingerprint or _model_fingerprint(key) != fingerprint
                or _active or _in_use or not runtime['available'] or runtime['busy']
                or runtime['instance'] != instance
                or instance and (command == 'load' or runtime['loaded'] != _file(key).name)):
            raise ValueError('The model is busy or has changed. Wait a moment, then choose it again.')
        _active, _stop, _progress = key, threading.Event(), 0.0
        _status = ('Loading ' if command == 'load' else 'Benchmarking ') + _title(key) + '…'
        _trial = dict(id=time.monotonic_ns(), running=True, status=_status)
        try:
            threading.Thread(target=_exercise, daemon=True,
                             args=(command, key, fingerprint, instance, _stop, changed)).start()
        except RuntimeError:
            _active, _trial, _status = '', {}, 'The model could not be started. Close other apps and try again.'
            raise
    changed()


def stop_trial(job):
    global _status
    with _lock:
        if not _trial.get('running') or _trial['id'] != job or _stop.is_set():
            raise ValueError('This has already ended. The result is in the list.')
        _stop.set()
        _status = _trial['status'] = 'Stopping…'


def update_activity(desktop):
    """Publish the active model job, with Stop bound to this exact job."""
    activities = getattr(desktop, 'activities', None)
    if not hasattr(activities, 'set_local'):
        return
    with _lock:
        key, stopped, progress, status = _active, _stop, _progress, _status
        total = 0 if _trial.get('running') else 100
    if not key:
        activities.drop_local('model-download')
        return

    def control(command, _item):
        if command == 'show':
            desktop.settings.show('models')
            return True
        if command == 'stop':
            stopped.set()
            update_activity(desktop)
            return True
        return False

    activities.set_local('model-download', app_key='org.lumenstep.settings.desktop',
                         app_id='org.lumenstep.settings', app_name='System Settings', icon_key='LumenSettings',
                         label=_title(key), status=status, completed=round(progress * total), total=total,
                         can_stop=True, stopping=stopped.is_set(), command=control)


def shutdown():
    """Leave an interrupted download resumable at next sign-in."""
    with _lock:
        _stop.set()


def _external(key, model, messages, on_text, cancelled, limit=1024):
    # No service discovery on send, no environment proxy, redirects or caller-supplied URLs.
    name, port = SERVICES[key]
    options = dict(model=model, messages=messages, stream=True, max_tokens=limit)
    payload = json.dumps(options).encode()
    conn = http.client.HTTPConnection('127.0.0.1', port, timeout=5)
    done = threading.Event()

    def interrupt(sock):
        while not done.wait(0.1):
            if cancelled():
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                return

    try:
        conn.connect()
        conn.sock.settimeout(max(120, limit // 12))
        threading.Thread(target=interrupt, args=(conn.sock,), daemon=True).start()
        if cancelled():
            return ''
        conn.request('POST', '/v1/chat/completions', payload, {'Content-Type': 'application/json'})
        with conn.getresponse() as response:
            if response.status != 200:
                raise ValueError(f'{name} could not answer. Check the selected model and message size.')
            return local_runtime.read_stream(response, on_text, cancelled, limit=limit)
    except (OSError, http.client.HTTPException):
        if cancelled():
            return ''
        raise ValueError(f'Could not reach {name}. Start the service and try again.') from None
    finally:
        done.set()
        conn.close()


def generate(provider_id, model, messages, on_text, cancelled, *, grammar=None, limit=1024):
    if 'LUMEN_PERSONAL' not in os.environ:
        raise ValueError('Models are not available in Preview.')
    if cancelled():
        return ''
    if (provider_id != 'local' or not supports_vision(model)) and any(
            isinstance(message.get('content'), list) for message in messages):
        raise ValueError('Choose an on-device model that supports images or remove the images before sending.')
    if provider_id != 'local':
        if model not in _services().get(provider_id, ()):
            raise ValueError('This service is not connected. Connect it in System Settings → Actions & AI, then choose a model.')
        return _external(provider_id, model, messages, on_text, cancelled, limit=limit)
    with _lock:
        if model not in CATALOG or not _installed(model):
            raise ValueError('This model is not on this computer. Download it in System Settings → Actions & AI, or choose another.')
        _in_use[model] = _in_use.get(model, 0) + 1
    try:
        _verify_model(model, cancelled)
        opts = _runtime_options(model)
        if limit != 1024:
            opts['limit'] = limit
        return local_runtime.generate(_file(model), messages, on_text, cancelled, grammar=grammar,
                                      **opts)
    except _Paused:
        return ''
    except OSError:
        raise ValueError('This model could not be opened. In System Settings → Actions & AI, remove it and download it again.') from None
    finally:
        with _lock:
            _in_use[model] -= 1
            if not _in_use[model]:
                del _in_use[model]
