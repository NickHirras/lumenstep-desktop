# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for pure-stdlib GGUF header and file inspection."""
import io
import os
from pathlib import Path
import struct
import tempfile
import unittest

import testenv
testenv.isolate()
import local_gguf


def _pack_str(text: str) -> bytes:
    raw = text.encode('utf-8')
    return struct.pack('<Q', len(raw)) + raw


def _pack_kv(key: str, vtype: int, payload: bytes) -> bytes:
    return _pack_str(key) + struct.pack('<I', vtype) + payload


def _build_gguf(entries: list[tuple[str, int, bytes]], *, version: int = 3, trailing: bytes = b'') -> bytes:
    header = struct.pack('<4sIQQ', b'GGUF', version, 0, len(entries))
    body = b''.join(_pack_kv(k, t, p) for k, t, p in entries)
    return header + body + trailing


def _uint32(val: int) -> tuple[int, bytes]:
    return 4, struct.pack('<I', val)


def _string(val: str) -> tuple[int, bytes]:
    return 8, _pack_str(val)


def _bool_array(vals: list[bool]) -> tuple[int, bytes]:
    return 9, struct.pack('<IQ', 7, len(vals)) + b''.join(struct.pack('<?', v) for v in vals)


def _uint32_array(vals: list[int]) -> tuple[int, bytes]:
    return 9, struct.pack('<IQ', 4, len(vals)) + b''.join(struct.pack('<I', v) for v in vals)


def _str_array(vals: list[str]) -> tuple[int, bytes]:
    return 9, struct.pack('<IQ', 8, len(vals)) + b''.join(_pack_str(v) for v in vals)


class LocalGGUFTest(unittest.TestCase):
    def test_supported_architectures_and_override(self):
        archs = local_gguf.supported_architectures()
        self.assertIn('qwen3', archs)
        self.assertIn('gemma4', archs)
        self.assertIn('qwen4exp', archs)
        self.assertNotIn('(unknown)', archs)
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            (p / 'architectures.txt').write_text('# comment\nllama\ngemma4\nBAD ARCH\n')
            self.assertEqual(local_gguf.supported_architectures(p), frozenset({'llama', 'gemma4'}))

    def test_dense_kv_math_matches_qwen3_4b(self):
        buf = _build_gguf([
            ('general.architecture', *_string('qwen3')),
            ('general.type', *_string('model')),
            ('general.name', *_string('Qwen3-4B')),
            ('qwen3.block_count', *_uint32(36)),
            ('qwen3.context_length', *_uint32(40960)),
            ('qwen3.embedding_length', *_uint32(2560)),
            ('qwen3.attention.head_count', *_uint32(32)),
            ('qwen3.attention.head_count_kv', *_uint32(8)),
            ('qwen3.attention.key_length', *_uint32(128)),
            ('qwen3.attention.value_length', *_uint32(128)),
            ('tokenizer.chat_template', *_string('{% if tools %}...{% endif %}')),
        ])
        meta = local_gguf.inspect_gguf_bytes(buf, 2_500_000_000)
        self.assertEqual(meta.architecture, 'qwen3')
        self.assertEqual(meta.file_type, 'model')
        self.assertEqual(meta.context_mib, 144)
        self.assertEqual(meta.active_bytes, 2_500_000_000)
        self.assertTrue(meta.has_chat_template)
        self.assertTrue(meta.supports_tools)

    def test_moe_and_sliding_window_prefix_stops_at_large_vocab(self):
        # 30 layers, 5 full layers with 2 KV heads, 25 SWA layers skipped.
        hkv = [8, 8, 8, 8, 8, 2] * 5
        swa = [True, True, True, True, True, False] * 5
        big_tokens = _str_array(['tok'] * 600)
        buf = _build_gguf([
            ('general.architecture', *_string('gemma4')),
            ('general.type', *_string('model')),
            ('general.name', *_string('gemma-4-26B-A4B-it')),
            ('general.license', *_string('apache-2.0')),
            ('gemma4.block_count', *_uint32(30)),
            ('gemma4.context_length', *_uint32(262144)),
            ('gemma4.embedding_length', *_uint32(2816)),
            ('gemma4.attention.head_count', *_uint32(16)),
            ('gemma4.attention.head_count_kv', *_uint32_array(hkv)),
            ('gemma4.attention.key_length', *_uint32(512)),
            ('gemma4.attention.value_length', *_uint32(512)),
            ('gemma4.attention.sliding_window_pattern', *_bool_array(swa)),
            ('gemma4.expert_count', *_uint32(128)),
            ('gemma4.expert_used_count', *_uint32(8)),
            ('tokenizer.ggml.tokens', *big_tokens),
            ('tokenizer.chat_template', *_string('{% if messages %}ok{% endif %}')),
        ])
        prefix = buf[:2048]
        meta = local_gguf.inspect_gguf_bytes(prefix, 14_618_145_824, fallback_chat_template='template')
        self.assertEqual(meta.context_mib, 20)
        self.assertEqual(meta.expert_count, 128)
        self.assertEqual(meta.expert_used_count, 8)
        self.assertLess(meta.active_bytes, 3_000_000_000)
        self.assertTrue(meta.has_chat_template)
        self.assertTrue(meta.supports_tools)

        # Full file inspection skips tokenizer.ggml.tokens and finds chat_template after it.
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'model.gguf'
            path.write_bytes(buf)
            full = local_gguf.inspect_gguf_file(path)
            self.assertTrue(full.has_chat_template)
            self.assertEqual(full.context_mib, 20)

    def test_projector_and_invalid_files(self):
        proj = _build_gguf([('general.architecture', *_string('clip'))])
        self.assertEqual(local_gguf.inspect_gguf_bytes(proj, len(proj)).file_type, 'projector')
        with self.assertRaises(ValueError):
            local_gguf.inspect_gguf_bytes(b'NOTGGUF' + b'\x00' * 32, 40)
        with self.assertRaises(ValueError):
            local_gguf.inspect_gguf_bytes(struct.pack('<4sIQQ', b'GGUF', 99, 0, 0), 24)


if __name__ == '__main__':
    unittest.main()
