# SPDX-License-Identifier: GPL-2.0-or-later
"""Pure-stdlib GGUF metadata inspection and llama.cpp architecture registry.

Works on either a bounded HTTP Range prefix (16-64 KiB) or a local file on
disk without loading vocabulary arrays into memory. Never executes code.
"""
from __future__ import annotations

from dataclasses import dataclass
import io
import os
from pathlib import Path
import re
import struct

_MAGIC = b'GGUF'
_MAX_KV_COUNT = 4096
_MAX_STRING_BYTES = 1024 * 1024
_MAX_INLINE_ARRAY = 512
_MAX_KEY_BYTES = 256
_ARCH_RE = re.compile(r'^[a-z0-9][a-z0-9_.-]{0,63}$')
_PROJECTOR_ARCHS = frozenset({'clip', 'mllama_vision', 'qwen2vl_vision'})
_TOOL_ARCH_PREFIXES = (
    'qwen2', 'qwen3', 'qwen4', 'gemma3', 'gemma4', 'llama', 'mistral',
    'deepseek', 'glm', 'command',
)

# Exact architecture strings from llama.cpp v1.2.0 src/llama-arch.cpp
# (excluding the '(unknown)' sentinel). Overridden by architectures.txt when
# the installed runtime provides one.
LLAMA_CPP_V1_2_0_ARCHS = frozenset({
    'afmoe', 'apertus', 'arcee', 'arctic', 'arwkv7',
    'baichuan', 'bailingmoe', 'bailingmoe2', 'bailingmoe3', 'beam', 'bert',
    'bienenelfe1', 'bitnet', 'bloom', 'chameleon', 'chatglm', 'clef',
    'clef-omni', 'clef2', 'clip', 'clover_moe', 'codeshell', 'cogvlm',
    'cohere2', 'cohere2moe', 'cohere_asr_v2', 'command-r', 'dbrx', 'deci',
    'deepseek', 'deepseek2', 'deepseek2-ocr', 'deepseek32', 'deepseek4', 'deepseek41',
    'dflash', 'domynedge', 'dots1', 'dots3note', 'dream', 'eagle3',
    'ergo', 'ernie4_5', 'ernie4_5-moe', 'eurobert', 'exaone', 'exaone-moe',
    'exaone4', 'falcon', 'falcon-h1', 'flint', 'gemma', 'gemma-embedding',
    'gemma-embedding2', 'gemma2', 'gemma3', 'gemma3n', 'gemma4', 'gemma4-assistant',
    'glm-dsa', 'glm4', 'glm4moe', 'glm5-next', 'gpt-oss', 'gpt2',
    'gptj', 'gptneox', 'granite', 'granite_swa', 'granitehybrid', 'granitemoe',
    'graniteswitch', 'grok', 'grovemoe', 'hrm_text', 'hunyuan-dense', 'hunyuan-moe',
    'hunyuan_vl', 'hy_v3', 'hy_v4', 'hy_v4_flash', 'inkling2', 'inkling2_loop',
    'internlm2', 'jais', 'jais2', 'jamba', 'jina-bert-v2', 'jina-bert-v3',
    'k2-horizon', 'kimi-k3', 'kimi-k31', 'kimi-linear', 'kokoro', 'kolibri1',
    'laguna', 'lfm2', 'lfm2moe', 'lfm3', 'limite', 'llada',
    'llada-moe', 'llama', 'llama-embed', 'llama4', 'maincoder', 'maion-coder',
    'mamba', 'mamba2', 'maple', 'mellum', 'metis16', 'mimo2',
    'minicpm', 'minicpm3', 'minicpm5_moe', 'minimax-01', 'minimax-m2', 'minimax-m3',
    'mistral-large4', 'mistral3', 'mistral4', 'modern-bert', 'moshi', 'mpt',
    'muse-glimmer', 'muse-spark', 'nanbeige', 'nemotron', 'nemotron_h', 'nemotron_h_moe',
    'neo-bert', 'nomic-bert', 'nomic-bert-moe', 'olmo', 'olmo2', 'olmoe',
    'openelm', 'orion', 'paddleocr', 'pangu-embedded', 'phi2', 'phi3',
    'phimoe', 'plamo', 'plamo2', 'plamo3', 'plm', 'pockettts',
    'qwen', 'qwen2', 'qwen2moe', 'qwen2vl', 'qwen3', 'qwen35',
    'qwen35moe', 'qwen3moe', 'qwen3next', 'qwen3tts', 'qwen3vl', 'qwen3vlmoe',
    'qwen4exp', 'raon1', 'refact', 'ricursive', 'rnd1', 'rwkv6',
    'rwkv6qwen2', 'rwkv7', 'seed_oss', 'sensenova_u1', 'smallthinker', 'smollm3',
    'spark2_5', 'stablelm', 'starcoder', 'starcoder2', 'step35', 't5',
    't5encoder', 'talkie', 'tiny-voca', 'vllm-decision2', 'wavtokenizer-dec', 'xing4_0',
    'xverse', 'zaya1', 'zonos3',
})

# GGUF metadata value type IDs mapped to (struct_format, byte_size).
_SCALAR_TYPES = {
    0: ('<B', 1),   # uint8
    1: ('<b', 1),   # int8
    2: ('<H', 2),   # uint16
    3: ('<h', 2),   # int16
    4: ('<I', 4),   # uint32
    5: ('<i', 4),   # int32
    6: ('<f', 4),   # float32
    7: ('<?', 1),   # bool
    10: ('<Q', 8),  # uint64
    11: ('<q', 8),  # int64
    12: ('<d', 8),  # float64
}


@dataclass(frozen=True)
class GGUFMeta:
    architecture: str
    file_type: str  # 'model' or 'projector'
    name: str
    size_label: str
    license: str
    license_link: str
    context_length: int
    context_mib: int
    expert_count: int
    expert_used_count: int
    active_bytes: int
    has_chat_template: bool
    supports_tools: bool


def supported_architectures(runtime_dir: Path | None = None) -> frozenset[str]:
    """Return GGUF architecture strings accepted by the installed llama.cpp runtime."""
    base = runtime_dir if runtime_dir is not None else Path('/usr/lib/lumenstep/inference')
    if runtime_dir is None and not base.exists() and Path(__file__).parent == Path('/desktop'):
        base = Path('/opt/inference')
    table = base / 'architectures.txt'
    try:
        if table.is_file() and not table.is_symlink() and table.stat().st_size <= 65536:
            found = {
                line.strip()
                for line in table.read_text(encoding='utf-8', errors='replace').splitlines()
                if line.strip() and not line.strip().startswith('#') and _ARCH_RE.match(line.strip())
            }
            if found:
                return frozenset(found)
    except OSError:
        pass
    return LLAMA_CPP_V1_2_0_ARCHS


def _as_int(value, default: int = 0) -> int:
    if isinstance(value, bool):
        return default
    if isinstance(value, int) and value >= 0:
        return value
    if isinstance(value, float) and value >= 0:
        return int(value)
    return default


def _as_str(value) -> str:
    return value.strip() if isinstance(value, str) else ''


def _template_supports_tools(template: str, architecture: str, file_type: str) -> bool:
    if file_type != 'model' or not template:
        return False
    low = template.lower()
    if any(token in low for token in ('tools', 'tool_call', 'custom_tools')):
        return True
    return architecture.startswith(_TOOL_ARCH_PREFIXES)


def _compute_context_mib(kv: dict, arch: str) -> int:
    """Estimate fp16 KV-cache MiB per 1,024 tokens from GGUF architecture metadata."""
    blocks = _as_int(kv.get(f'{arch}.block_count'))
    if not blocks:
        return 0
    emb = _as_int(kv.get(f'{arch}.embedding_length'))
    heads_raw = kv.get(f'{arch}.attention.head_count')
    if isinstance(heads_raw, list) and heads_raw:
        head_count = max(1, sum(_as_int(x) for x in heads_raw) // len(heads_raw))
    else:
        head_count = _as_int(heads_raw)
    default_dim = emb // head_count if head_count else 0
    klen = _as_int(kv.get(f'{arch}.attention.key_length')) or default_dim
    vlen = _as_int(kv.get(f'{arch}.attention.value_length')) or klen
    if not (klen and vlen):
        return 0

    hkv_raw = kv.get(f'{arch}.attention.head_count_kv')
    swa_pat = kv.get(f'{arch}.attention.sliding_window_pattern')
    has_swa = isinstance(swa_pat, list) and len(swa_pat) >= blocks

    if isinstance(hkv_raw, list):
        kv_bytes_per_tok = 0
        for idx, entry in enumerate(hkv_raw[:blocks]):
            if has_swa and bool(swa_pat[idx]):
                continue
            hkv = _as_int(entry, head_count)
            kv_bytes_per_tok += hkv * (klen + vlen) * 2
    else:
        hkv = _as_int(hkv_raw, head_count)
        if not hkv:
            return 0
        if has_swa:
            full_layers = sum(1 for flag in swa_pat[:blocks] if not bool(flag))
        else:
            full_layers = blocks
        kv_bytes_per_tok = full_layers * hkv * (klen + vlen) * 2

    if kv_bytes_per_tok <= 0:
        return 16
    return max(16, int(round(kv_bytes_per_tok * 1024 / (1024 * 1024))))


def _build_meta(kv: dict, total_size: int, *, fallback_chat_template: str = '') -> GGUFMeta:
    arch = _as_str(kv.get('general.architecture'))
    raw_type = _as_str(kv.get('general.type')).lower()
    if raw_type == 'projector' or arch in _PROJECTOR_ARCHS:
        file_type = 'projector'
    else:
        file_type = 'model'

    name = _as_str(kv.get('general.name'))
    size_label = _as_str(kv.get('general.size_label'))
    license_name = _as_str(kv.get('general.license'))
    license_link = _as_str(kv.get('general.license.link'))
    context_length = _as_int(kv.get(f'{arch}.context_length')) if arch else 0
    context_mib = _compute_context_mib(kv, arch) if (arch and file_type == 'model') else 0

    expert_count = _as_int(kv.get(f'{arch}.expert_count')) if arch else 0
    expert_used_count = _as_int(kv.get(f'{arch}.expert_used_count')) if arch else 0
    size = max(0, int(total_size))
    if file_type == 'model' and expert_count > expert_used_count > 0:
        active_ratio = min(1.0, (expert_used_count / expert_count) + 0.10)
        active_bytes = int(size * active_ratio)
    else:
        active_bytes = size

    template = _as_str(kv.get('tokenizer.chat_template')) or _as_str(fallback_chat_template)
    has_chat_template = bool(template)
    supports_tools = _template_supports_tools(template, arch, file_type)
    return GGUFMeta(
        architecture=arch,
        file_type=file_type,
        name=name,
        size_label=size_label,
        license=license_name,
        license_link=license_link,
        context_length=context_length,
        context_mib=context_mib,
        expert_count=expert_count,
        expert_used_count=expert_used_count,
        active_bytes=active_bytes,
        has_chat_template=has_chat_template,
        supports_tools=supports_tools,
    )


def _parse_header_bytes(buf: bytes) -> tuple[int, int]:
    if len(buf) < 24:
        raise ValueError('The file is too small to be a GGUF model.')
    magic, version, _n_tensors, n_kv = struct.unpack_from('<4sIQQ', buf, 0)
    if magic != _MAGIC or version not in (2, 3):
        raise ValueError('This file is not a supported GGUF v2 or v3 model.')
    if n_kv > _MAX_KV_COUNT:
        raise ValueError('This GGUF header lists too many metadata entries.')
    return version, n_kv


def inspect_gguf_bytes(buf: bytes, total_size: int, *, fallback_chat_template: str = '') -> GGUFMeta:
    """Parse GGUF metadata from an in-memory prefix buffer."""
    _version, n_kv = _parse_header_bytes(buf)
    pos = 24
    end = len(buf)
    kv: dict = {}

    def read_bytes(length: int) -> bytes:
        nonlocal pos
        if pos + length > end:
            raise EOFError
        out = buf[pos:pos + length]
        pos += length
        return out

    def read_str() -> str:
        (ln,) = struct.unpack('<Q', read_bytes(8))
        if ln > _MAX_STRING_BYTES:
            raise EOFError
        return read_bytes(ln).decode('utf-8', 'replace')

    def read_val(vtype: int):
        if vtype == 8:
            return read_str()
        if vtype == 9:
            atype, alen = struct.unpack('<IQ', read_bytes(12))
            if alen > _MAX_INLINE_ARRAY:
                raise EOFError
            return [read_val(atype) for _ in range(alen)]
        spec = _SCALAR_TYPES.get(vtype)
        if spec is None:
            raise EOFError
        fmt, sz = spec
        return struct.unpack(fmt, read_bytes(sz))[0]

    for _ in range(n_kv):
        try:
            key_len = struct.unpack('<Q', read_bytes(8))[0]
            if key_len > _MAX_KEY_BYTES:
                break
            key = read_bytes(key_len).decode('utf-8', 'replace')
            (vtype,) = struct.unpack('<I', read_bytes(4))
            val = read_val(vtype)
            kv[key] = val
        except EOFError:
            break

    return _build_meta(kv, total_size, fallback_chat_template=fallback_chat_template)


def _no_follow_read(path: str, flags: int) -> int:
    return os.open(path, flags | os.O_NOFOLLOW | os.O_NONBLOCK)


def _parse_stream(stream: io.BufferedReader, file_size: int) -> GGUFMeta:
    header = stream.read(24)
    _version, n_kv = _parse_header_bytes(header)
    kv: dict = {}

    def read_exact(length: int) -> bytes:
        if length < 0 or stream.tell() + length > file_size:
            raise EOFError
        data = stream.read(length)
        if len(data) != length:
            raise EOFError
        return data

    def skip_bytes(length: int) -> None:
        if length < 0 or stream.tell() + length > file_size:
            raise EOFError
        stream.seek(length, io.SEEK_CUR)

    def read_str() -> str:
        (ln,) = struct.unpack('<Q', read_exact(8))
        if ln > _MAX_STRING_BYTES:
            raise ValueError('A GGUF metadata string is unexpectedly large.')
        return read_exact(ln).decode('utf-8', 'replace')

    def skip_str() -> None:
        (ln,) = struct.unpack('<Q', read_exact(8))
        if ln > _MAX_STRING_BYTES:
            raise ValueError('A GGUF metadata string is unexpectedly large.')
        skip_bytes(ln)

    def skip_array(atype: int, alen: int) -> None:
        spec = _SCALAR_TYPES.get(atype)
        if spec is not None:
            skip_bytes(spec[1] * alen)
            return
        if atype == 8:
            for _ in range(alen):
                skip_str()
            return
        if atype == 9:
            for _ in range(alen):
                sub_t, sub_n = struct.unpack('<IQ', read_exact(12))
                skip_array(sub_t, sub_n)
            return
        raise ValueError('Unknown GGUF metadata array type.')

    def read_val(vtype: int):
        if vtype == 8:
            return read_str()
        if vtype == 9:
            atype, alen = struct.unpack('<IQ', read_exact(12))
            if alen > _MAX_INLINE_ARRAY:
                skip_array(atype, alen)
                return None
            return [read_val(atype) for _ in range(alen)]
        spec = _SCALAR_TYPES.get(vtype)
        if spec is None:
            raise ValueError('Unknown GGUF metadata value type.')
        fmt, sz = spec
        return struct.unpack(fmt, read_exact(sz))[0]

    for _ in range(n_kv):
        try:
            (key_len,) = struct.unpack('<Q', read_exact(8))
            if key_len > _MAX_KEY_BYTES:
                raise ValueError('A GGUF metadata key is unexpectedly large.')
            key = read_exact(key_len).decode('utf-8', 'replace')
            (vtype,) = struct.unpack('<I', read_exact(4))
            # Never load large tokenizer arrays into Python objects.
            if vtype == 9 and key.startswith('tokenizer.ggml.'):
                atype, alen = struct.unpack('<IQ', read_exact(12))
                skip_array(atype, alen)
                continue
            val = read_val(vtype)
            if val is not None:
                kv[key] = val
        except EOFError:
            break

    return _build_meta(kv, file_size)


def inspect_gguf_file(path: Path) -> GGUFMeta:
    """Inspect a local GGUF file without following symlinks or loading vocab arrays."""
    file_size = path.lstat().st_size
    with open(path, 'rb', opener=_no_follow_read) as handle:
        return _parse_stream(handle, file_size)
