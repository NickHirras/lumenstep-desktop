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
    active_size: int = 0  # bytes read per token (MoE models read far less than total weights)
    architecture: str = ''
    publisher: str = ''
    license_name: str = ''
    origin: str = 'catalog'  # 'catalog', 'huggingface', or 'imported'
    parts: tuple[Artifact, ...] = ()

    @property
    def total_size(self):
        weights = sum(part.size for part in self.parts) if self.parts else self.size
        return weights + (self.projector.size if self.projector else 0)

    @property
    def effective_active_size(self):
        return self.active_size or (sum(part.size for part in self.parts) if self.parts else self.size)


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
        context_mib=40, longest=16384, active_size=2_380_000_000),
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
_queued: list[str] = []
TRIAL_SECONDS = 60
_TEST_ABOVE = 5_000_000_000  # bytes. A larger model is tested as soon as it is downloaded.
_PREDICTED_FAST = 18.0  # tokens/s estimate required to recommend a large model before Optimize
_FRONT_STARTERS = ('qwen3-4b', 'gemma4-26b', 'qwen3-0.6b', 'smolvlm-500m')
_MAX_CUSTOM_BYTES = 524288
_MAX_CUSTOM_MODELS = 64
_SAFE_DIGEST = re.compile(r'^[0-9a-f]{64}$')
_CUSTOM_ID = re.compile(r'^[a-z0-9][a-z0-9._-]{0,127}$')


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


def _shard_path(key: str, index: int) -> Path:
    return _root() / f'{key}-part{index:02d}.gguf'


def _custom_path() -> Path:
    return _root() / 'custom.json'


def _artifact_from_dict(raw) -> Artifact | None:
    if not isinstance(raw, dict):
        return None
    name, source, size, digest = raw.get('name'), raw.get('source'), raw.get('size'), raw.get('digest')
    if (not isinstance(name, str) or not isinstance(source, str)
            or type(size) is not int or size <= 0
            or not isinstance(digest, str) or not _SAFE_DIGEST.match(digest)):
        return None
    return Artifact(name=name[:160], source=source[:512], size=size, digest=digest)


def _artifact_to_dict(item: Artifact) -> dict:
    return dict(name=item.name, source=item.source, size=item.size, digest=item.digest)


def _custom_models() -> dict[str, Model]:
    path = _custom_path()
    try:
        info = _fingerprint(path)
        if not info or info[0] > _MAX_CUSTOM_BYTES:
            return {}
        data = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    out = {}
    for key, raw in list(data.items())[:_MAX_CUSTOM_MODELS]:
        if key in CATALOG or not isinstance(key, str) or not _CUSTOM_ID.match(key) or not isinstance(raw, dict):
            continue
        base = _artifact_from_dict(raw)
        if base is None:
            continue
        proj = _artifact_from_dict(raw['projector']) if raw.get('projector') else None
        parts_list = []
        for entry in raw.get('parts') or ():
            part = _artifact_from_dict(entry)
            if part is None:
                parts_list = []
                break
            parts_list.append(part)
        origin = raw.get('origin') if raw.get('origin') in ('huggingface', 'imported') else 'huggingface'
        ctx_mib = raw.get('context_mib') if type(raw.get('context_mib')) is int and 0 <= raw['context_mib'] <= 4096 else 0
        longest = raw.get('longest') if type(raw.get('longest')) is int and raw['longest'] >= local_runtime.CONTEXT else local_runtime.CONTEXT
        active_size = raw.get('active_size') if type(raw.get('active_size')) is int and raw['active_size'] >= 0 else 0
        out[key] = Model(
            name=base.name, source=base.source, size=base.size, digest=base.digest,
            terms=str(raw.get('terms') or '')[:512],
            projector=proj,
            context_mib=ctx_mib,
            longest=longest,
            tools=bool(raw.get('tools', True)),
            active_size=active_size,
            architecture=str(raw.get('architecture') or '')[:64],
            publisher=str(raw.get('publisher') or '')[:120],
            license_name=str(raw.get('license_name') or '')[:120],
            origin=origin,
            parts=tuple(parts_list),
        )
    return out


def _save_custom_models(entries: dict[str, Model]) -> None:
    payload = {}
    for key, spec in entries.items():
        if key in CATALOG:
            continue
        row = dict(
            **_artifact_to_dict(spec),
            terms=spec.terms,
            projector=_artifact_to_dict(spec.projector) if spec.projector else None,
            context_mib=spec.context_mib,
            longest=spec.longest,
            tools=spec.tools,
            active_size=spec.active_size,
            architecture=spec.architecture,
            publisher=spec.publisher,
            license_name=spec.license_name,
            origin=spec.origin,
            parts=[_artifact_to_dict(p) for p in spec.parts],
        )
        payload[key] = row
    policy.save(_custom_path(), json.dumps(payload))


def all_models() -> dict[str, Model]:
    """Return built-in starter models merged with user-added Hugging Face and imported models."""
    custom = _custom_models()
    if not custom:
        return dict(CATALOG)
    merged = dict(CATALOG)
    for key, spec in custom.items():
        merged.setdefault(key, spec)
    return merged


def get_model(key: str) -> Model | None:
    if key in CATALOG:
        return CATALOG[key]
    return _custom_models().get(key)


def supports_vision(model: str) -> bool:
    spec = get_model(model)
    return spec is not None and spec.projector is not None


def _projector(key: str) -> Path:
    if not supports_vision(key):
        raise ValueError('Choose a model that supports images.')
    return _file(key + '-mmproj')


def _weight_files(key: str, spec: Model | None = None):
    spec = spec or get_model(key)
    if spec is None:
        return
    if spec.parts and len(spec.parts) > 1:
        for idx, part in enumerate(spec.parts, 1):
            yield _shard_path(key, idx), part
    else:
        yield _file(key), spec


def _files(key):
    spec = get_model(key)
    if spec is None:
        raise KeyError(key)
    yield from _weight_files(key, spec)
    if spec.projector is not None:
        yield _projector(key), spec.projector


def _primary_file(key: str, spec: Model | None = None) -> Path:
    spec = spec or get_model(key)
    if spec and spec.parts and len(spec.parts) > 1:
        return _shard_path(key, 1)
    return _file(key)


def _window(key):
    """The longest context that leaves headroom beside the model.

    Follows installed memory so a conversation keeps its length while other apps come and go.
    """
    spec = get_model(key)
    if spec is None:
        return local_runtime.Window()
    ram, _ = _capacity()
    os_headroom = (8 << 30) if ram >= (48 << 30) else (6 << 30)
    tiers = (65536, 32768, 16384, 8192)
    primary = _primary_file(key, spec)
    for tokens in tiers:
        spare = local_runtime.SPARE_MIB + spec.context_mib * (tokens - local_runtime.CONTEXT) // 1024
        if (spec.context_mib and tokens <= spec.longest and ram >= spec.total_size + (spare << 20) + os_headroom
                and not local_runtime.fixed_context(primary)):
            return local_runtime.Window(tokens, spare)
    return local_runtime.Window()


def context(provider, model):
    """Tokens for a request and its answer. A connected service may have no more than the smallest window."""
    return _window(model).tokens if provider == 'local' and get_model(model) is not None else local_runtime.CONTEXT


def _runtime_options(key):
    spec = get_model(key)
    options = {'window': window} if (window := _window(key)) != local_runtime.Window() else {}
    if supports_vision(key):
        options['projector'] = _projector(key)
    if spec and spec.parts and len(spec.parts) > 1:
        options['shards'] = tuple(_shard_path(key, idx) for idx in range(1, len(spec.parts) + 1))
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
    if base:
        return 'Ryzen AI · ' + CATALOG[base].name
    spec = get_model(item)
    return spec.name if spec else item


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
    if 'LUMEN_PERSONAL' not in os.environ:
        return 0
    spec = get_model(key)
    if spec is None or not _installed(key):
        return 0
    return local_runtime.speed(_primary_file(key, spec), **_runtime_options(key), **options)


def _large_enough(ram, threads):
    _, gib, cores = _RECOMMENDED[0]
    return ram >= gib << 30 and threads >= cores


def estimate_fit(spec: Model, *, ram: int, threads: int, spare_mib: int = local_runtime.SPARE_MIB,
                 speed: float = 0, mem_bw: float = 0, vram: int = 0, peer_tps: float = 0,
                 peer_active_bytes: int = 0) -> dict:
    """Physics-based memory and speed fit estimate for any dense or MoE model."""
    size = spec.total_size
    need = size + (spare_mib << 20)
    fits_ram = ram >= need + (1 << 30)
    fits_vram = vram >= need
    active_gb = max(0.2, spec.effective_active_size / 1e9)
    predicted_tps = 0.0
    if fits_vram:
        predicted_tps = 30.0
    else:
        if mem_bw > 0:
            predicted_tps = max(predicted_tps, (mem_bw * 0.55) / active_gb)
        if peer_tps > 0 and peer_active_bytes > 0:
            predicted_tps = max(predicted_tps, peer_tps * ((peer_active_bytes / 1e9) / active_gb))
    quick = bool(speed >= SLOW) if speed else bool(fits_vram or predicted_tps >= _PREDICTED_FAST or size <= _TEST_ABOVE)
    return dict(need=need, fits_ram=fits_ram, fits_vram=fits_vram, predicted_tps=predicted_tps, quick=quick)


def _expect_quick_large():
    """Whether something shows that the large model will be quick here. Without it, do not recommend 15 GB."""
    spec = CATALOG[_LARGE]
    peer_spec = CATALOG.get(_PEER)
    info = estimate_fit(
        spec,
        ram=_capacity()[0],
        threads=_capacity()[1],
        spare_mib=_window(_LARGE).spare_mib,
        mem_bw=local_runtime.memory_speed(),
        vram=local_runtime.graphics_memory(),
        peer_tps=_speed(_PEER, main_memory=True) if peer_spec else 0,
        peer_active_bytes=peer_spec.effective_active_size if peer_spec else 0,
    )
    return info['quick']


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


def _capabilities(spec: Model) -> str:
    if spec.projector and spec.tools:
        return 'Text, images & tools'
    if spec.projector:
        return 'Pictures & text'
    if spec.tools:
        return 'Text & tools'
    return 'Chat only'


def _top_speed(benchmarks: list[str]) -> str:
    best_tps = -1.0
    best_label = ''
    for line in benchmarks or ():
        if not isinstance(line, str) or 'Test failed' in line:
            continue
        match = re.search(r'Speed ([0-9.]+) tokens/s', line)
        label = line.split(' · ', 1)[0].strip()
        if match:
            tps = float(match.group(1))
            if tps > best_tps:
                best_tps = tps
                best_label = label
    if best_tps >= 0 and best_label:
        return f'{best_tps:.0f} tokens/s on {best_label}'
    return ''


def _default():
    models = all_models()
    path = _root() / 'preferred'
    try:
        info = _fingerprint(path)
        if info and info[0] <= 128:
            preferred = path.read_text().strip()
            if preferred in models and _installed(preferred):
                return preferred
    except (OSError, ValueError):
        pass
    return next((k for k in (*_suitable(), *models) if k in models and _installed(k)), '')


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
        for key, spec in all_models().items():
            if runtime.get('loaded') == _primary_file(key, spec).name and runtime.get('instance'):
                return dict(name=spec.name, device=runtime['device'], busy=bool(runtime['busy'] or _in_use),
                            remaining=runtime['remaining'], instance=runtime['instance'],
                            **{k: runtime[k] for k in fields if k in runtime})
    return {}


def performance():
    return policy.preference(_root()) if 'LUMEN_PERSONAL' in os.environ else 'automatic'


def _starter_ids(recommended: str) -> set[str]:
    picks = [recommended] if recommended in CATALOG else []
    for key in _FRONT_STARTERS:
        if key in CATALOG and key not in picks:
            picks.append(key)
        if len(picks) >= 4:
            break
    return set(picks)


def snapshot():
    allowed = 'LUMEN_PERSONAL' in os.environ
    runtime = local_runtime.status() if allowed else {}
    recommended = _recommendation()
    capacity = _capacity()
    starters = _starter_ids(recommended)
    catalog_all = all_models()
    models = []
    with _lock:
        queued_set = set(_queued)
    for key, spec in catalog_all.items():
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
            benchmarks = local_runtime.benchmarks(_primary_file(key, spec), **_runtime_options(key))
        publisher = spec.publisher or spec.source.partition('/')[0]
        if spec.origin == 'imported':
            detail = 'Imported GGUF' + (f' · {spec.license_name}' if spec.license_name else '')
        elif spec.terms:
            detail = publisher + (' · ' + spec.license_name if spec.license_name else ' · Gemma terms')
        else:
            detail = publisher + (' · ' + spec.license_name if spec.license_name else ' · Apache 2.0')
        win = _window(key)
        is_starter = key in starters
        is_extra = (spec.origin == 'catalog' and not is_starter and not installed and not partial
                    and key != _active and key not in queued_set)
        models.append(dict(
            id=key, name=spec.name, terms=spec.terms,
            **_guidance(spec, key == recommended, *capacity, win.spare_mib, _speed(key)),
            benchmarks=benchmarks, detail=detail,
            capabilities=_capabilities(spec),
            contextTokens=win.tokens,
            topSpeed=_top_speed(benchmarks),
            origin=spec.origin,
            architecture=spec.architecture,
            starter=is_starter,
            extraStarter=is_extra,
            queued=key in queued_set,
            size=f'{spec.total_size / 1e9:.2f} GB', installed=installed, partial=partial,
        ))
    models.sort(key=lambda row: (not row['installed'], not row['recommended'], not row['starter']))
    if allowed:
        for model in models.copy():
            if model['id'] in ryzen.BUNDLES:
                companion = _companion_row(model['id'], model['installed'])
                if companion:
                    models.append(companion)
    connected = _services() if allowed else {}
    loaded = next((spec.name for key, spec in catalog_all.items()
                   if _primary_file(key, spec).name == runtime.get('loaded')), '')
    with _lock:
        services = [dict(id=key, name=name, connected=key in connected,
                         detail='Connecting…' if key in _connecting else
                         f'127.0.0.1:{port} · May use online services')
                    for key, (name, port) in SERVICES.items()]
        return dict(defaultModel=_default() if allowed else '', allowed=allowed, performance=performance(),
                    available=bool(runtime.get('available')), loaded=loaded,
                    device=runtime.get('device', ''), instance=runtime.get('instance', ''),
                    busy=bool(runtime.get('busy')), models=models,
                    queued=list(_queued),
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
        catalog_all = all_models()
        models = [dict(id=k, label=m.name, efforts=[], context=context('local', k))
                  for k, m in catalog_all.items() if _installed(k)]
        models.sort(key=lambda m: m['id'] != preferred)
        vision = [m['id'] for m in models if supports_vision(m['id'])]
        add('local', 'On This Device', models, 'Offline · Text and images' if vision else 'Offline · Safe Mode tools',
            vision_models=vision, picture_only_models=[k for k in vision if not catalog_all[k].tools])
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
    if base or len(entries) > 1:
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


def _optimize(key, stopped, changed):
    global _status
    path = _primary_file(key)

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


def _probe_custom_tools(key, stopped):
    spec = get_model(key)
    if spec is None or spec.origin == 'catalog' or not spec.tools or stopped.is_set():
        return
    if not local_runtime.supports_tools_probe(_primary_file(key, spec), **_runtime_options(key),
                                              cancelled=stopped.is_set):
        with _lock:
            custom = _custom_models()
            if key in custom:
                existing = custom[key]
                custom[key] = Model(
                    name=existing.name, source=existing.source, size=existing.size, digest=existing.digest,
                    terms=existing.terms, projector=existing.projector, context_mib=existing.context_mib,
                    longest=existing.longest, tools=False, active_size=existing.active_size,
                    architecture=existing.architecture, publisher=existing.publisher,
                    license_name=existing.license_name, origin=existing.origin, parts=existing.parts,
                )
                _save_custom_models(custom)


def _should_autotest(key: str) -> bool:
    if _companion(key):
        return False
    spec = get_model(key)
    if spec is None:
        return False
    if spec.total_size > _TEST_ABOVE:
        return True
    try:
        return len(local_runtime.processors(_primary_file(key, spec))) > 1
    except (OSError, ValueError):
        return False


def _start_next_queued(changed):
    global _active, _progress, _stop, _status
    with _lock:
        if _active or not _queued:
            return
        next_key = _queued.pop(0)
        if not local_runtime.status()['available']:
            _queued.clear()
            return
        if _companion(next_key) or get_model(next_key) is not None:
            _active, _progress, _stop = next_key, 0.0, threading.Event()
            _status = f'Downloading {_title(next_key)}…'
            threading.Thread(target=_job, args=('install', next_key, _stop, changed), daemon=True).start()


def _job(command, key, stopped, changed):
    global _status, _active
    try:
        if command == 'install':
            _download(key, stopped, changed)
            if _should_autotest(key):
                _test_download(key, stopped, changed)
            _probe_custom_tools(key, stopped)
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
        _start_next_queued(changed)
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
            elif not base and get_model(item_id) is None:
                raise ValueError('Choose a model.')
            elif command == 'default':
                if not _installed(item_id):
                    raise ValueError('Download the model first.')
                policy.save(_ensure_root()/'preferred', item_id)
                _status = f'{_title(item_id)} is the default on this device.'
            elif command == 'cancel' and item_id in _queued:
                _queued.remove(item_id)
                _status = f'{_title(item_id)} removed from download queue.'
            elif command == 'cancel' and item_id == _active:
                _stop.set()
                _status = 'Stopping…'
            elif command in ('install', 'optimize'):
                if not local_runtime.status()['available']:
                    raise ValueError(local_runtime.NOT_INSTALLED)
                if base and not (_installed(base) and local_runtime.supports_ryzen(base)):
                    raise ValueError('This download needs the original model, a Ryzen AI processor and lumenstep-inference-ryzen. Install what is missing first.')
                if command == 'optimize' and not _installed(item_id):
                    raise ValueError('Download the model first.')
                if _active:
                    if command == 'install' and item_id != _active and item_id not in _queued:
                        _queued.append(item_id)
                        _status = f'{_title(item_id)} queued to download next.'
                    elif command == 'optimize':
                        raise ValueError('Another model is being downloaded or tested. Wait for it to finish, or cancel it.')
                    changed()
                    return
                _active, _progress, _stop = item_id, 0.0, threading.Event()
                _status = ('Optimizing ' if command == 'optimize' else 'Downloading ') + _title(item_id) + '…'
            elif command == 'remove':
                key = base or item_id
                path = _primary_file(key)
                if key in (_active, _companion(_active)) or key in _in_use:
                    raise ValueError('This model is in use. Cancel its download or test, or wait for the answer, then remove it.')
                if key in _queued:
                    _queued.remove(key)
                runtime = local_runtime.status()
                if runtime['loaded'] == path.name and not local_runtime.unload(expected=runtime['instance']):
                    raise ValueError('This model is answering. Wait for it to finish, then remove it.')
                _ensure_root()
                targets = list(p for p, *_ in ryzen.files(_root(), base)) if base else list(p for p, _ in _files(key))
                for target in targets:
                    target.unlink(missing_ok=True)
                    target.with_suffix('.part').unlink(missing_ok=True)
                    _verified.pop(target, None)
                if not base and key not in CATALOG:
                    custom = _custom_models()
                    if key in custom:
                        custom.pop(key, None)
                        _save_custom_models(custom)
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


def install_hf(repo_id: str, quant_id: str, changed=lambda: None) -> str:
    """Register a verified Hugging Face repo/quantization and start or queue its download."""
    if 'LUMEN_PERSONAL' not in os.environ:
        raise ValueError('Models are not available in Preview.')
    import local_hf
    ram, _ = _capacity()
    vram = local_runtime.graphics_memory()
    summary = local_hf.inspect_repo(repo_id, ram=ram, vram=vram, probe=True)
    if not summary.get('compatible'):
        raise ValueError(summary.get('reason') or 'This model is not compatible with the installed runtime.')
    sha = summary.get('sha') or ''
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError('Could not pin an exact Hugging Face revision for this model.')
    quant = next((q for q in summary.get('quants') or () if q['id'] == quant_id), None)
    if quant is None:
        quant = next((q for q in summary.get('quants') or () if q['id'] == summary.get('defaultQuant')), None)
    if quant is None or not quant.get('files'):
        raise ValueError('Choose a valid quantization for this model.')

    model_id = quant['modelId']
    files = quant['files']
    first = files[0]
    source_prefix = f"{summary['repoId']}/resolve/{sha}/"
    parts = tuple(
        Artifact(f"{summary['name']} part {idx}/{len(files)}", source_prefix + f['path'], f['size'], f['sha256'])
        for idx, f in enumerate(files, 1)
    ) if len(files) > 1 else ()
    proj_raw = quant.get('projector')
    projector = (Artifact(f"{summary['name']} image projector", source_prefix + proj_raw['path'],
                          proj_raw['size'], proj_raw['sha256'])
                 if proj_raw else None)
    lic = summary.get('license') or ''
    terms = (summary.get('licenseLink') or '') if summary.get('licenseReview') else ''
    spec = Model(
        name=f"{summary['name']} · {quant['label']}",
        source=source_prefix + first['path'],
        size=first['size'],
        digest=first['sha256'],
        terms=terms,
        projector=projector,
        context_mib=int(summary.get('contextMib') or 0),
        longest=max(local_runtime.CONTEXT, min(65536, int(summary.get('contextLength') or local_runtime.CONTEXT))),
        tools=bool(summary.get('tools', True)),
        active_size=int(quant.get('activeSize') or quant['weightsSize']),
        architecture=str(summary.get('architecture') or ''),
        publisher=str(summary.get('owner') or ''),
        license_name=lic,
        origin='huggingface',
        parts=parts,
    )
    with _lock:
        _ensure_root()
        custom = _custom_models()
        custom[model_id] = spec
        _save_custom_models(custom)
    action('install', model_id, changed)
    return model_id


def _copy_and_hash(src: Path, dst: Path, stopped: threading.Event, changed, prior: int, total: int) -> tuple[int, str]:
    global _progress
    partial = dst.with_suffix('.part')
    digest = hashlib.sha256()
    copied = 0
    last_update = 0.0
    try:
        with open(src, 'rb', opener=_no_follow) as reader, open(partial, 'wb', opener=_no_follow) as writer:
            while chunk := reader.read(1024 * 1024):
                if stopped.is_set():
                    raise _Paused
                writer.write(chunk)
                digest.update(chunk)
                copied += len(chunk)
                now = time.monotonic()
                if total > 0 and now - last_update >= 0.5:
                    with _lock:
                        _progress = (prior + copied) / total
                    changed()
                    last_update = now
            writer.flush()
            os.fsync(writer.fileno())
        if stopped.is_set():
            raise _Paused
        partial.replace(dst)
        return copied, digest.hexdigest()
    except Exception:
        partial.unlink(missing_ok=True)
        raise


def import_gguf(source_path: str | Path, changed=lambda: None) -> str:
    """Validate and copy a local GGUF file (plus matching shards/mmproj) into the models folder."""
    global _active, _progress, _stop, _status
    if 'LUMEN_PERSONAL' not in os.environ:
        raise ValueError('Models are not available in Preview.')
    if not local_runtime.status()['available']:
        raise ValueError(local_runtime.NOT_INSTALLED)
    import local_gguf
    import protected_paths

    src = Path(source_path).expanduser()
    if not src.is_absolute():
        raise ValueError('Choose an absolute path to a GGUF file.')
    if src.is_symlink() or not src.is_file():
        raise ValueError('Choose a regular GGUF file (symbolic links are not imported).')
    resolved = src.resolve()
    if protected_paths.is_protected_credential_path(resolved):
        raise ValueError('Files inside protected folders cannot be imported as models.')

    meta = local_gguf.inspect_gguf_file(src)
    if meta.file_type == 'projector':
        raise ValueError('That file is an image projector. Choose the main .gguf language model file; a matching mmproj file in the same folder will be included automatically.')
    if meta.architecture not in local_gguf.supported_architectures():
        raise ValueError(f'This model uses the {meta.architecture or "unknown"} architecture, which is not supported by the installed runtime.')
    if not meta.has_chat_template:
        raise ValueError('This GGUF file has no chat template and cannot be used in Assistant conversations.')

    shard_match = re.match(r'^(.+)-(\d{5})-of-(\d{5})\.gguf$', src.name, re.IGNORECASE)
    if shard_match:
        base, _idx, total_s = shard_match.groups()
        total_n = int(total_s)
        shard_paths = [src.parent / f'{base}-{i:05d}-of-{total_n:05d}.gguf' for i in range(1, total_n + 1)]
        if not all(p.is_file() and not p.is_symlink() for p in shard_paths):
            raise ValueError('Some split GGUF shard files are missing from this folder.')
    else:
        shard_paths = [src]

    # Auto-pair a single unambiguous mmproj file in the same directory.
    mmprojs = sorted(
        p for p in src.parent.glob('*.gguf')
        if p.is_file() and not p.is_symlink() and re.search(r'(?:^|[-_])mmproj(?:[-_.]|$)', p.name, re.IGNORECASE)
    )
    proj_src = mmprojs[0] if len(mmprojs) == 1 else None
    total_bytes = sum(p.lstat().st_size for p in shard_paths) + (proj_src.lstat().st_size if proj_src else 0)
    root = _ensure_root()
    if shutil.disk_usage(root).free < total_bytes + (64 << 20):
        raise ValueError('There is not enough free storage to import this model.')

    stem_slug = re.sub(r'[^a-z0-9._-]+', '-', src.stem.lower()).strip('-')[:80] or 'model'
    model_id = f'imp-{stem_slug}'
    if model_id in CATALOG or get_model(model_id) is not None:
        model_id = f'{model_id}-{int(time.time())}'

    with _lock:
        if _active:
            raise ValueError('Another model job is running. Wait for it to finish or cancel it before importing.')
        _active, _progress, _stop = model_id, 0.0, threading.Event()
        display_name = meta.name or src.stem
        _status = f'Importing {display_name}…'
    changed()

    def run_import():
        global _active, _progress, _status
        created_paths = []
        try:
            prior = 0
            part_artifacts = []
            for idx, spath in enumerate(shard_paths, 1):
                dst = _shard_path(model_id, idx) if len(shard_paths) > 1 else _file(model_id)
                created_paths.append(dst)
                size, digest = _copy_and_hash(spath, dst, _stop, changed, prior, total_bytes)
                prior += size
                part_artifacts.append(Artifact(f'{display_name} part {idx}/{len(shard_paths)}', spath.name, size, digest))
            proj_art = None
            if proj_src is not None:
                pdst = _file(model_id + '-mmproj')
                created_paths.append(pdst)
                psize, pdigest = _copy_and_hash(proj_src, pdst, _stop, changed, prior, total_bytes)
                proj_art = Artifact(f'{display_name} image projector', proj_src.name, psize, pdigest)
            active_bytes = int(sum(a.size for a in part_artifacts) * (meta.active_bytes / max(1, shard_paths[0].lstat().st_size)))
            spec = Model(
                name=display_name[:120],
                source=src.name,
                size=part_artifacts[0].size,
                digest=part_artifacts[0].digest,
                projector=proj_art,
                context_mib=meta.context_mib,
                longest=max(local_runtime.CONTEXT, min(65536, meta.context_length or local_runtime.CONTEXT)),
                tools=meta.supports_tools,
                active_size=min(sum(a.size for a in part_artifacts), max(1, active_bytes)),
                architecture=meta.architecture,
                publisher='Local file',
                license_name=meta.license,
                origin='imported',
                parts=tuple(part_artifacts) if len(part_artifacts) > 1 else (),
            )
            with _lock:
                custom = _custom_models()
                custom[model_id] = spec
                _save_custom_models(custom)
                _progress = 1.0
                _status = f'{spec.name} is ready in Assistant.'
            if _should_autotest(model_id):
                _test_download(model_id, _stop, changed)
            _probe_custom_tools(model_id, _stop)
        except _Paused:
            for p in created_paths:
                p.unlink(missing_ok=True)
            with _lock:
                _status = 'Import canceled.'
        except (OSError, ValueError, RuntimeError) as exc:
            for p in created_paths:
                p.unlink(missing_ok=True)
            with _lock:
                _status = str(exc) or 'Could not import this model file.'
        finally:
            with _lock:
                _active = ''
            _start_next_queued(changed)
            changed()

    threading.Thread(target=run_import, daemon=True).start()
    return model_id


def dashboard():
    """Local metadata only. Keep file identities inside the shell."""
    if 'LUMEN_PERSONAL' not in os.environ:
        return {}
    runtime = local_runtime.status(resources=True)
    installed = {}
    for key in all_models():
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
        path = _primary_file(key)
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
                or get_model(key) is None or not fingerprint or _model_fingerprint(key) != fingerprint
                or _active or _in_use or not runtime['available'] or runtime['busy']
                or runtime['instance'] != instance
                or instance and (command == 'load' or runtime['loaded'] != _primary_file(key).name)):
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
        _queued.clear()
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
        spec = get_model(model)
        if spec is None or not _installed(model):
            raise ValueError('This model is not on this computer. Download it in System Settings → Actions & AI, or choose another.')
        _in_use[model] = _in_use.get(model, 0) + 1
    try:
        _verify_model(model, cancelled)
        opts = _runtime_options(model)
        if limit != 1024:
            opts['limit'] = limit
        return local_runtime.generate(_primary_file(model, spec), messages, on_text, cancelled, grammar=grammar,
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
