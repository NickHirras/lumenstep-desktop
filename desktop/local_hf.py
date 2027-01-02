# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only Hugging Face GGUF discovery and repo inspection.

No network request runs until the user opens Browse Hugging Face, searches,
selects a repository, or confirms a download. Redirects must stay on HTTPS.
"""
from __future__ import annotations

from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

import local_gguf

_HF_HOST = 'huggingface.co'
_HF_BASE = 'https://huggingface.co'
_MAX_JSON_BYTES = 2 * 1024 * 1024
_PROBE_BYTES = 16384
_TIMEOUT = 10
_CACHE_TTL = 300.0
_HEX40 = re.compile(r'^[0-9a-f]{40}$')
_HEX64 = re.compile(r'^[0-9a-f]{64}$')
_REPO_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}$')
_URL_REPO_RE = re.compile(
    r'^https://(?:www\.)?huggingface\.co/([A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95})(?:[/?#].*)?$',
    re.IGNORECASE,
)
_MMPROJ_RE = re.compile(r'(?:^|/|-|_)mmproj(?:[-_.]|$)', re.IGNORECASE)
_SHARD_RE = re.compile(r'^(?P<base>.+)-(?P<index>\d{5})-of-(?P<total>\d{5})\.gguf$', re.IGNORECASE)
_HELPER_RE = re.compile(r'(?:^|/)(?:dflash|mtp|eagle\d*|for[-_]test)[-_]|(?:^|/)MTP/|imatrix|vocab[-_]', re.IGNORECASE)
_QUANT_RE = re.compile(
    r'(?:^|[-_.])((?:UD-)?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_[0-9A-Z_]+|BF16|F16|F32|FP16|FP32))(?=$|[-_.])',
    re.IGNORECASE,
)
_EXCLUDED_TAGS = frozenset({
    'text-to-speech', 'text-to-image', 'automatic-speech-recognition',
    'feature-extraction', 'sentence-similarity', 'audio-to-audio',
    'image-to-image', 'text-to-video', 'text-to-audio',
})
_DEFAULT_QUANT_ORDER = (
    'Q4_K_M', 'UD-Q4_K_M', 'UD-Q4_K_XL', 'Q4_K_S', 'UD-Q4_K_S', 'Q4_0', 'IQ4_XS', 'UD-IQ4_XS', 'IQ4_NL', 'UD-IQ4_NL', 'Q4_1',
    'Q5_K_M', 'UD-Q5_K_M', 'UD-Q5_K_XL', 'Q5_K_S', 'UD-Q5_K_S', 'Q5_0', 'Q6_K', 'UD-Q6_K', 'UD-Q6_K_XL', 'Q8_0', 'UD-Q8_K_XL',
    'Q3_K_M', 'UD-Q3_K_XL', 'Q3_K_L', 'Q3_K_S', 'IQ3_M', 'UD-IQ3_S', 'IQ3_XXS', 'UD-IQ3_XXS',
    'Q2_K', 'UD-Q2_K_XL', 'IQ2_M', 'UD-IQ2_M', 'IQ2_XS', 'UD-IQ2_XS', 'IQ2_XXS', 'UD-IQ2_XXS', 'IQ1_M', 'UD-IQ1_M', 'IQ1_S', 'UD-IQ1_S',
    'BF16', 'F16', 'F32',
)
_PROJECTOR_ORDER = ('Q8_0', 'F16', 'BF16', 'Q4_K_M', 'F32')

_cache_lock = threading.Lock()
_repo_cache: dict[str, tuple[float, dict]] = {}
_probe_cache: dict[str, tuple[float, local_gguf.GGUFMeta]] = {}


class _StrictHTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        parsed = urllib.parse.urlparse(newurl)
        if parsed.scheme != 'https' or parsed.username or parsed.password:
            raise urllib.error.URLError('Refused unsafe redirect from Hugging Face.')
        if parsed.port not in (None, 443):
            raise urllib.error.URLError('Refused non-standard port redirect from Hugging Face.')
        return super().redirect_request(req, fp, code, msg, headers, newurl)


_OPENER = urllib.request.build_opener(_StrictHTTPSRedirect)


@dataclass(frozen=True)
class HFFile:
    path: str
    size: int
    sha256: str


@dataclass(frozen=True)
class HFQuant:
    id: str
    label: str
    files: tuple[HFFile, ...]
    total_size: int
    projector: HFFile | None = None

    @property
    def download_size(self) -> int:
        return self.total_size + (self.projector.size if self.projector else 0)


def _fixture() -> dict | None:
    raw = os.environ.get('LUMEN_HF_FIXTURE', '').strip()
    if not raw:
        return None
    if raw.startswith('{'):
        data = json.loads(raw)
    else:
        data = json.loads(Path(raw).read_text(encoding='utf-8'))
    if not isinstance(data, dict):
        raise ValueError('Invalid Hugging Face fixture.')
    return data


def _http_get(url: str, *, max_bytes: int, headers: dict[str, str] | None = None) -> tuple[int, dict, bytes]:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme != 'https' or parsed.username or parsed.password or parsed.port not in (None, 443):
        raise ValueError('Only standard HTTPS Hugging Face addresses are allowed.')
    req_headers = {'User-Agent': 'LumenStep/1.0'}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, headers=req_headers)
    with _OPENER.open(req, timeout=_TIMEOUT) as resp:
        data = resp.read(max_bytes + 1)
        if len(data) > max_bytes:
            raise ValueError('The response from Hugging Face was unexpectedly large.')
        return int(getattr(resp, 'status', 200)), dict(resp.headers.items()), data


def _fetch_json(url: str):
    _status, _headers, raw = _http_get(url, max_bytes=_MAX_JSON_BYTES, headers={'Accept': 'application/json'})
    return json.loads(raw.decode('utf-8'))


def parse_repo_query(query: str) -> str:
    """Return 'owner/repo' if query is a Hugging Face repo URL or slug, else ''."""
    text = (query or '').strip()
    if not text:
        return ''
    match = _URL_REPO_RE.match(text)
    if match:
        candidate = match.group(1).rstrip('/')
        return candidate if _REPO_RE.match(candidate) else ''
    cleaned = text.strip('/')
    if _REPO_RE.match(cleaned) and '..' not in cleaned:
        return cleaned
    return ''


def _license_info(repo: dict) -> tuple[str, str]:
    card = repo.get('cardData') if isinstance(repo.get('cardData'), dict) else {}
    raw_lic = card.get('license')
    if isinstance(raw_lic, list) and raw_lic:
        lic = str(raw_lic[0]).strip()
    elif isinstance(raw_lic, str):
        lic = raw_lic.strip()
    else:
        lic = ''
    if not lic:
        for tag in repo.get('tags') or ():
            if isinstance(tag, str) and tag.startswith('license:'):
                lic = tag.split(':', 1)[1].strip()
                break
    link = str(card.get('license_link') or '').strip()
    if lic.lower() == 'gemma' and not link:
        link = 'https://ai.google.dev/gemma/terms'
    return lic or 'Check model card', link


def _clean_title(repo_id: str) -> str:
    name = repo_id.split('/', 1)[-1]
    name = re.sub(r'[-_]+gguf$', '', name, flags=re.IGNORECASE)
    name = re.sub(r'[-_]+it$', '', name, flags=re.IGNORECASE)
    return name.replace('_', ' ').replace('-', ' ').strip() or repo_id


def _quant_label(filename: str) -> str:
    stem = Path(filename).name
    stem = _SHARD_RE.sub(r'\g<base>.gguf', stem)
    match = _QUANT_RE.search(stem)
    if match:
        return match.group(1).upper()
    return Path(stem).stem


def _quant_rank(label: str) -> tuple[int, str]:
    up = label.upper()
    try:
        return (_DEFAULT_QUANT_ORDER.index(up), up)
    except ValueError:
        return (len(_DEFAULT_QUANT_ORDER), up)


def _pick_projector(projectors: list[HFFile]) -> HFFile | None:
    if not projectors:
        return None

    def score(item: HFFile):
        lbl = _quant_label(item.path).upper()
        try:
            idx = _PROJECTOR_ORDER.index(lbl)
        except ValueError:
            idx = len(_PROJECTOR_ORDER)
        return (idx, item.size, item.path)

    return min(projectors, key=score)


def _sanitize_slug(text: str) -> str:
    return re.sub(r'[^a-z0-9._-]+', '-', text.lower()).strip('-') or 'model'


def make_model_id(repo_id: str, quant_id: str) -> str:
    """Deterministic local ID for a Hugging Face repo + quantization."""
    owner, repo = repo_id.split('/', 1)
    slug = f'hf-{_sanitize_slug(owner)}--{_sanitize_slug(repo)}--{_sanitize_slug(quant_id)}'
    return slug[:120].strip('-')


def _group_files(siblings: list) -> tuple[list[HFQuant], HFFile | None]:
    projectors: list[HFFile] = []
    singles: dict[str, HFFile] = {}
    shards: dict[str, dict[int, tuple[int, HFFile]]] = {}

    for entry in siblings or ():
        if not isinstance(entry, dict):
            continue
        rpath = entry.get('rfilename')
        if not isinstance(rpath, str) or not rpath.lower().endswith('.gguf'):
            continue
        if '..' in Path(rpath).parts or rpath.startswith('/'):
            continue
        lfs = entry.get('lfs') if isinstance(entry.get('lfs'), dict) else {}
        digest = str(lfs.get('sha256') or '').lower()
        size = lfs.get('size') or entry.get('size') or 0
        if not _HEX64.match(digest) or not isinstance(size, int) or size <= 0:
            continue
        hf_file = HFFile(path=rpath, size=size, sha256=digest)
        if _MMPROJ_RE.search(rpath):
            projectors.append(hf_file)
            continue
        if _HELPER_RE.search(rpath):
            continue
        shard_match = _SHARD_RE.match(rpath)
        if shard_match:
            base = shard_match.group('base')
            idx = int(shard_match.group('index'))
            total = int(shard_match.group('total'))
            if 1 <= idx <= total <= 64:
                shards.setdefault(base, {})[idx] = (total, hf_file)
            continue
        singles[rpath] = hf_file

    projector = _pick_projector(projectors)
    by_label: dict[str, HFQuant] = {}

    for rpath, item in singles.items():
        lbl = _quant_label(rpath)
        qid = _sanitize_slug(lbl)
        candidate = HFQuant(id=qid, label=lbl, files=(item,), total_size=item.size, projector=projector)
        existing = by_label.get(qid)
        if existing is None or candidate.total_size < existing.total_size:
            by_label[qid] = candidate

    for base, parts_map in shards.items():
        totals = {t for t, _ in parts_map.values()}
        if len(totals) != 1:
            continue
        total = next(iter(totals))
        if set(parts_map.keys()) != set(range(1, total + 1)):
            continue
        ordered = tuple(parts_map[i][1] for i in range(1, total + 1))
        lbl = _quant_label(ordered[0].path)
        qid = _sanitize_slug(lbl)
        candidate = HFQuant(
            id=qid,
            label=lbl,
            files=ordered,
            total_size=sum(f.size for f in ordered),
            projector=projector,
        )
        existing = by_label.get(qid)
        if existing is None or candidate.total_size < existing.total_size:
            by_label[qid] = candidate

    quants = sorted(by_label.values(), key=lambda q: (_quant_rank(q.label), q.total_size))
    return quants, projector


def pick_quantization(quants: list[HFQuant], ram: int, vram: int = 0) -> HFQuant | None:
    """Pick the best default quantization for this computer's RAM and VRAM."""
    if not quants:
        return None
    by_pref = sorted(quants, key=lambda q: (_quant_rank(q.label), q.download_size))

    def fits(q: HFQuant) -> bool:
        return (vram >= q.download_size + (1 << 30)) or (ram >= q.download_size + (4 << 30))

    # Prefer 4-bit quality tiers that leave headroom for context and the OS.
    for tier in ('Q4_K_M', 'UD-Q4_K_M', 'UD-Q4_K_XL', 'Q4_K_S', 'UD-Q4_K_S', 'Q4_0', 'IQ4_XS', 'UD-IQ4_XS', 'IQ4_NL', 'UD-IQ4_NL'):
        for q in by_pref:
            if q.label.upper() == tier and fits(q):
                return q
    for q in by_pref:
        up = q.label.upper()
        if up in ('BF16', 'F16', 'F32') or up.startswith(('IQ1_', 'UD-IQ1_', 'IQ2_XXS', 'UD-IQ2_XXS')):
            continue
        if fits(q):
            return q
    # Nothing fits comfortably: show the standard preferred quant (e.g. Q4_K_M) as Too large.
    return by_pref[0]


def _fetch_repo_raw(repo_id: str) -> dict:
    if not _REPO_RE.match(repo_id):
        raise ValueError('Enter a valid Hugging Face repository name like owner/model.')
    fix = _fixture()
    if fix is not None:
        repos = fix.get('repos') or {}
        if repo_id in repos:
            return repos[repo_id]
        for entry in fix.get('search') or ():
            if entry.get('id') == repo_id:
                return entry
        raise ValueError(f'Repository {repo_id} was not found.')

    now = time.monotonic()
    with _cache_lock:
        cached = _repo_cache.get(repo_id)
        if cached and now - cached[0] < _CACHE_TTL:
            return cached[1]
    url = f'{_HF_BASE}/api/models/{urllib.parse.quote(repo_id, safe="/")}?blobs=true'
    data = _fetch_json(url)
    if not isinstance(data, dict):
        raise ValueError('Hugging Face returned an unexpected response.')
    with _cache_lock:
        _repo_cache[repo_id] = (now, data)
    return data


def _probe_remote_gguf(repo_id: str, sha: str, file_path: str, file_size: int,
                       fallback_chat_template: str) -> local_gguf.GGUFMeta | None:
    if _fixture() is not None:
        return None
    cache_key = f'{repo_id}@{sha}:{file_path}'
    now = time.monotonic()
    with _cache_lock:
        cached = _probe_cache.get(cache_key)
        if cached and now - cached[0] < _CACHE_TTL:
            return cached[1]
    url = (f'{_HF_BASE}/{urllib.parse.quote(repo_id, safe="/")}/resolve/'
           f'{sha}/{urllib.parse.quote(file_path, safe="/")}')
    try:
        status, _headers, buf = _http_get(url, max_bytes=_PROBE_BYTES,
                                          headers={'Range': f'bytes=0-{_PROBE_BYTES - 1}'})
        if status not in (200, 206):
            return None
        meta = local_gguf.inspect_gguf_bytes(buf, file_size, fallback_chat_template=fallback_chat_template)
    except (OSError, ValueError, urllib.error.URLError):
        return None
    with _cache_lock:
        _probe_cache[cache_key] = (now, meta)
    return meta


def _default_context_mib(total_size: int) -> int:
    # Conservative fallback when the 16 KiB Range probe cannot read attention dims.
    if total_size <= 0:
        return 64
    return max(32, min(192, int(round((total_size / 1e9) * 16))))


def _template_supports_tools(template: str, arch: str) -> bool:
    if not template:
        return False
    low = template.lower()
    if any(tok in low for tok in ('tools', 'tool_call', 'custom_tools')):
        return True
    return arch.startswith(('qwen2', 'qwen3', 'qwen4', 'gemma3', 'gemma4', 'llama', 'mistral', 'deepseek', 'glm'))


def _needs_license_review(license_name: str, license_link: str) -> bool:
    low = (license_name or '').strip().lower()
    if low in ('apache-2.0', 'mit', 'bsd-2-clause', 'bsd-3-clause', 'isc', 'cc0-1.0', 'unlicense'):
        return False
    return True


def _repo_summary(repo: dict, *, ram: int, vram: int, supported_archs: frozenset[str],
                  probe: bool, direct: bool) -> dict | None:
    repo_id = str(repo.get('id') or '').strip()
    if not _REPO_RE.match(repo_id):
        return None
    tag = str(repo.get('pipeline_tag') or '').strip().lower()
    if tag in _EXCLUDED_TAGS and not direct:
        return None
    gguf = repo.get('gguf') if isinstance(repo.get('gguf'), dict) else {}
    arch = str(gguf.get('architecture') or '').strip()
    chat_template = str(gguf.get('chat_template') or '').strip()
    if arch and arch not in supported_archs:
        if not direct:
            return None
        lic, lic_link = _license_info(repo)
        return dict(
            repoId=repo_id,
            name=_clean_title(repo_id),
            owner=repo_id.split('/', 1)[0],
            architecture=arch,
            license=lic,
            licenseLink=lic_link,
            licenseReview=_needs_license_review(lic, lic_link),
            compatible=False,
            reason=f'Uses the {arch} architecture, which is not supported by the installed runtime.',
            vision=False,
            tools=False,
            downloads=int(repo.get('downloads') or 0),
            likes=int(repo.get('likes') or 0),
            quants=[],
            defaultQuant='',
            sha='',
        )
    if not chat_template and not direct:
        return None

    quants, projector = _group_files(repo.get('siblings') or [])
    if direct and not quants:
        lic, lic_link = _license_info(repo)
        return dict(
            repoId=repo_id,
            name=_clean_title(repo_id),
            owner=repo_id.split('/', 1)[0],
            architecture=arch,
            license=lic,
            licenseLink=lic_link,
            licenseReview=_needs_license_review(lic, lic_link),
            compatible=False,
            reason='This repository has no verified GGUF model files ready for download.',
            vision=False,
            tools=False,
            downloads=int(repo.get('downloads') or 0),
            likes=int(repo.get('likes') or 0),
            quants=[],
            defaultQuant='',
            sha='',
        )

    sha = str(repo.get('sha') or '').lower()
    if quants and not _HEX40.match(sha):
        if not direct:
            return None
        sha = ''
    chosen = pick_quantization(quants, ram, vram)
    meta = None
    if probe and chosen and sha:
        meta = _probe_remote_gguf(repo_id, sha, chosen.files[0].path, chosen.files[0].size, chat_template)
    if meta and meta.architecture:
        arch = meta.architecture
        if arch not in supported_archs and not direct:
            return None

    max_ctx = int(gguf.get('context_length') or (meta.context_length if meta else 0) or 4096)
    ctx_mib = (meta.context_mib if (meta and meta.context_mib) else
               int(repo.get('context_mib') or _default_context_mib(chosen.total_size if chosen else 0)))
    expert_cnt = meta.expert_count if meta else int(repo.get('expert_count') or 0)
    expert_used = meta.expert_used_count if meta else int(repo.get('expert_used_count') or 0)
    if expert_cnt > expert_used > 0:
        active_ratio = min(1.0, (expert_used / expert_cnt) + 0.10)
    else:
        active_ratio = 1.0

    has_vision = bool(projector is not None or tag in ('image-text-to-text', 'any-to-any'))
    tools = bool(meta.supports_tools if meta else _template_supports_tools(chat_template, arch, ))
    lic, lic_link = _license_info(repo)

    quant_rows = []
    for q in quants:
        active_bytes = int(q.total_size * active_ratio)
        quant_rows.append(dict(
            id=q.id,
            label=q.label,
            size=q.download_size,
            weightsSize=q.total_size,
            activeSize=active_bytes,
            sizeText=f'{q.download_size / 1e9:.2f} GB',
            recommended=(chosen is not None and q.id == chosen.id),
            files=[dict(path=f.path, size=f.size, sha256=f.sha256) for f in q.files],
            projector=(dict(path=q.projector.path, size=q.projector.size, sha256=q.projector.sha256)
                       if q.projector else None),
            modelId=make_model_id(repo_id, q.id),
        ))

    return dict(
        repoId=repo_id,
        name=_clean_title(repo_id),
        owner=repo_id.split('/', 1)[0],
        architecture=arch,
        license=lic,
        licenseLink=lic_link,
        licenseReview=_needs_license_review(lic, lic_link),
        compatible=bool(not arch or arch in supported_archs) and bool(quants or not direct),
        reason='',
        vision=has_vision,
        tools=tools,
        contextLength=max_ctx,
        contextMib=ctx_mib,
        expertCount=expert_cnt,
        expertUsedCount=expert_used,
        activeRatio=active_ratio,
        downloads=int(repo.get('downloads') or 0),
        likes=int(repo.get('likes') or 0),
        sha=sha,
        quants=quant_rows,
        defaultQuant=chosen.id if chosen else '',
        hasProjector=projector is not None,
    )


def inspect_repo(repo_id: str, *, ram: int = 0, vram: int = 0,
                 supported_archs: frozenset[str] | None = None, probe: bool = True) -> dict:
    """Fetch full repository metadata, immutable SHA, grouped quants, and fit data."""
    if ram <= 0:
        ram = os.sysconf('SC_PHYS_PAGES') * os.sysconf('SC_PAGE_SIZE')
    archs = supported_archs if supported_archs is not None else local_gguf.supported_architectures()
    raw = _fetch_repo_raw(repo_id)
    summary = _repo_summary(raw, ram=ram, vram=vram, supported_archs=archs, probe=probe, direct=True)
    if summary is None:
        raise ValueError('Could not read metadata for this repository.')
    return summary


def search_models(query: str, *, limit: int = 16, ram: int = 0, vram: int = 0,
                  supported_archs: frozenset[str] | None = None) -> list[dict]:
    """Search conversational GGUF models compatible with the installed runtime.

    A pasted Hugging Face URL or 'owner/repo' slug inspects that repository directly.
    """
    if ram <= 0:
        ram = os.sysconf('SC_PHYS_PAGES') * os.sysconf('SC_PAGE_SIZE')
    archs = supported_archs if supported_archs is not None else local_gguf.supported_architectures()

    direct_repo = parse_repo_query(query)
    if direct_repo:
        return [inspect_repo(direct_repo, ram=ram, vram=vram, supported_archs=archs, probe=True)]

    fix = _fixture()
    q = (query or '').strip()
    if fix is not None:
        raw_list = list(fix.get('search') or [])
        if q:
            terms = q.lower().split()
            raw_list = [
                r for r in raw_list
                if all(t in f"{r.get('id', '')} {(r.get('gguf') or {}).get('architecture', '')}".lower()
                       for t in terms)
            ]
    else:
        params = [
            ('filter', 'gguf,conversational'),
            ('sort', 'downloads'),
            ('direction', '-1'),
            ('limit', str(max(24, limit * 2))),
            ('expand[]', 'gguf'),
            ('expand[]', 'cardData'),
            ('expand[]', 'pipeline_tag'),
        ]
        if q:
            params.append(('search', q))
        url = f'{_HF_BASE}/api/models?{urllib.parse.urlencode(params)}'
        raw_list = _fetch_json(url)
        if not isinstance(raw_list, list):
            raise ValueError('Hugging Face returned an unexpected search response.')

    results = []
    for entry in raw_list:
        if len(results) >= limit:
            break
        if not isinstance(entry, dict):
            continue
        summary = _repo_summary(entry, ram=ram, vram=vram, supported_archs=archs, probe=False, direct=False)
        if summary is None:
            continue
        # Enrich search cards with blob list / SHA / probe when missing from list endpoint.
        if not summary['quants'] and summary['compatible']:
            try:
                detailed = inspect_repo(summary['repoId'], ram=ram, vram=vram,
                                        supported_archs=archs, probe=(len(results) < 8))
            except (OSError, ValueError, urllib.error.URLError):
                continue
            if not detailed['compatible'] or not detailed['quants']:
                continue
            summary = detailed
        results.append(summary)
    return results
