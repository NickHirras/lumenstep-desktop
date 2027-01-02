# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for Hugging Face discovery, quant grouping, and strict HTTPS."""
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import urllib.error

import testenv
testenv.isolate()
import local_hf

SHA = 'a' * 40
DIG1 = '1' * 64
DIG2 = '2' * 64
DIG3 = '3' * 64
DIG4 = '4' * 64


def _sample_fixture():
    return {
        'search': [
            {
                'id': 'example/Qwen3-30B-A3B-GGUF',
                'sha': SHA,
                'pipeline_tag': 'text-generation',
                'downloads': 50000,
                'likes': 400,
                'cardData': {'license': 'apache-2.0'},
                'gguf': {
                    'architecture': 'qwen3moe',
                    'context_length': 40960,
                    'chat_template': '{% if tools %}ok{% endif %}',
                },
                'expert_count': 128,
                'expert_used_count': 8,
                'context_mib': 96,
                'siblings': [
                    {'rfilename': 'dflash-helper.gguf', 'lfs': {'size': 1000, 'sha256': DIG1}},
                    {'rfilename': 'MTP/mtp-Qwen3-30B-A3B-Q4_K_M.gguf', 'lfs': {'size': 1_500_000_000, 'sha256': DIG1}},
                    {'rfilename': 'mtp-Qwen3-30B-A3B-Q8_0.gguf', 'lfs': {'size': 2_500_000_000, 'sha256': DIG1}},
                    {'rfilename': 'Qwen3-30B-A3B-Q4_K_M-00001-of-00002.gguf',
                     'lfs': {'size': 10_000_000_000, 'sha256': DIG1}},
                    {'rfilename': 'Qwen3-30B-A3B-Q4_K_M-00002-of-00002.gguf',
                     'lfs': {'size': 8_000_000_000, 'sha256': DIG2}},
                    {'rfilename': 'Qwen3-30B-A3B-Q8_0.gguf',
                     'lfs': {'size': 32_000_000_000, 'sha256': DIG3}},
                    {'rfilename': 'incomplete-00001-of-00002.gguf',
                     'lfs': {'size': 5_000_000_000, 'sha256': DIG4}},
                ],
            },
            {
                'id': 'example/Vision-Model-GGUF',
                'sha': SHA,
                'pipeline_tag': 'image-text-to-text',
                'downloads': 20000,
                'cardData': {'license': 'gemma'},
                'gguf': {
                    'architecture': 'gemma4',
                    'context_length': 65536,
                    'chat_template': '{% for m in messages %}{% endfor %}',
                },
                'siblings': [
                    {'rfilename': 'vision-Q4_0.gguf', 'lfs': {'size': 4_000_000_000, 'sha256': DIG1}},
                    {'rfilename': 'mmproj-vision-Q8_0.gguf', 'lfs': {'size': 500_000_000, 'sha256': DIG2}},
                    {'rfilename': 'mmproj-vision-F16.gguf', 'lfs': {'size': 900_000_000, 'sha256': DIG3}},
                ],
            },
            {
                'id': 'example/TTS-Model-GGUF',
                'sha': SHA,
                'pipeline_tag': 'text-to-speech',
                'gguf': {'architecture': 'minitts', 'chat_template': 'x'},
                'siblings': [{'rfilename': 'tts.gguf', 'lfs': {'size': 50_000_000, 'sha256': DIG1}}],
            },
            {
                'id': 'example/Unknown-Arch-GGUF',
                'sha': SHA,
                'pipeline_tag': 'text-generation',
                'gguf': {'architecture': 'alien_arch_99', 'chat_template': 'x'},
                'siblings': [{'rfilename': 'alien-Q4_K_M.gguf', 'lfs': {'size': 1_000_000_000, 'sha256': DIG1}}],
            },
        ],
        'repos': {},
    }


class LocalHFTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        fix_path = Path(self.tmp.name) / 'hf.json'
        fix_path.write_text(json.dumps(_sample_fixture()))
        self.enterContext(patch.dict(os.environ, LUMEN_HF_FIXTURE=str(fix_path)))

    def test_parse_repo_query(self):
        self.assertEqual(local_hf.parse_repo_query('unsloth/Qwen3-30B-A3B-GGUF'), 'unsloth/Qwen3-30B-A3B-GGUF')
        self.assertEqual(local_hf.parse_repo_query('https://huggingface.co/ggml-org/gemma-4-26B-A4B-it-GGUF/tree/main'),
                         'ggml-org/gemma-4-26B-A4B-it-GGUF')
        self.assertEqual(local_hf.parse_repo_query('qwen coder'), '')
        self.assertEqual(local_hf.parse_repo_query('http://huggingface.co/a/b'), '')

    def test_search_filters_and_grouping(self):
        rows = local_hf.search_models('', ram=32 << 30, vram=0)
        ids = [r['repoId'] for r in rows]
        self.assertEqual(ids, ['example/Qwen3-30B-A3B-GGUF', 'example/Vision-Model-GGUF'])

        moe = rows[0]
        # Complete sharded Q4_K_M + Q8_0 kept; helper and incomplete shard dropped.
        self.assertEqual([q['label'] for q in moe['quants']], ['Q4_K_M', 'Q8_0'])
        self.assertEqual(moe['defaultQuant'], 'q4_k_m')
        self.assertEqual(len(moe['quants'][0]['files']), 2)
        self.assertEqual(moe['quants'][0]['size'], 18_000_000_000)
        self.assertLess(moe['quants'][0]['activeSize'], 4_000_000_000)
        self.assertFalse(moe['licenseReview'])

        vis = rows[1]
        self.assertTrue(vis['vision'])
        self.assertTrue(vis['hasProjector'])
        self.assertTrue(vis['licenseReview'])
        self.assertFalse(vis['tools']) if 'tools' not in vis else self.assertTrue(vis['tools'])
        self.assertEqual(vis['quants'][0]['projector']['path'], 'mmproj-vision-Q8_0.gguf')
        self.assertEqual(vis['quants'][0]['size'], 4_500_000_000)

    def test_pick_quantization_matches_fit_headroom(self):
        # 31.8 GB Q3 and 12 GB IQ1 should NOT be auto-selected on a 32 GiB host; default to preferred Q4_K_M.
        quants = [
            local_hf.HFQuant('ud-iq1_s', 'UD-IQ1_S', (local_hf.HFFile('a.gguf', 12 << 30, DIG1),), 12 << 30),
            local_hf.HFQuant('ud-q3_k_xl', 'UD-Q3_K_XL', (local_hf.HFFile('b.gguf', 31 << 30, DIG2),), 31 << 30),
            local_hf.HFQuant('q4_k_m', 'Q4_K_M', (local_hf.HFFile('c.gguf', 36 << 30, DIG3),), 36 << 30),
        ]
        chosen = local_hf.pick_quantization(quants, ram=32 << 30, vram=0)
        self.assertEqual(chosen.id, 'q4_k_m')
        # With a 48 GiB GPU, Q4_K_M fits VRAM and wins.
        self.assertEqual(local_hf.pick_quantization(quants, ram=32 << 30, vram=48 << 30).id, 'q4_k_m')

    def test_direct_unsupported_repo_explains_reason(self):
        rows = local_hf.search_models('example/Unknown-Arch-GGUF', ram=32 << 30)
        self.assertEqual(len(rows), 1)
        self.assertFalse(rows[0]['compatible'])
        self.assertIn('alien_arch_99', rows[0]['reason'])

    def test_redirect_rejects_http_and_ports(self):
        handler = local_hf._StrictHTTPSRedirect()
        import urllib.request
        req = urllib.request.Request('https://huggingface.co/api/models')
        with self.assertRaises(urllib.error.URLError):
            handler.redirect_request(req, None, 302, 'Found', {}, 'http://evil.example/x')
        with self.assertRaises(urllib.error.URLError):
            handler.redirect_request(req, None, 302, 'Found', {}, 'https://evil.example:8443/x')


if __name__ == '__main__':
    unittest.main()
