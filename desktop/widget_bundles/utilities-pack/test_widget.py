# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for Utilities Pack (Calc / Dict / Translate)."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


class UtilitiesPackBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('utilities-pack')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_16_cell_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'utilities-pack')
        self.assertEqual(self.manifest['category'], 'utilities_ai')
        self.assertEqual(self.manifest['order'], 19)
        self.assertEqual(self.manifest['sizes'], ['medium', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertEqual(self.manifest['refresh']['mode'], 'event')
        self.assertEqual(self.manifest['source']['type'], 'utilities.dashboard_pack')
        self.assertFalse(self.plugin.private_source)

        mod = self.plugin.module
        self.assertEqual(mod.SOURCE_TYPES, ('utilities.dashboard_pack',))
        self.assertEqual(mod.ACTION_PREFIXES, ('utilpack.',))
        self.assertEqual(mod.refresh_policy({}, {})['mode'], 'event')
        self.assertEqual(mod.refresh_policy({}, {})['effective_mode'], 'event')

        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_calculator_keypad_and_safe_ast(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}

        # Keypad flow: C -> ( -> 7 -> + -> 8 -> ) -> * -> 2 -> =
        for key in ('C', '(', '7', '+', '8', ')', '*', '2'):
            res = mod.on_action(None, 'utilpack.calc_key', {'key': key}, {}, state)
            self.assertTrue(res['ok'], res)
        eq = mod.on_action(None, 'utilpack.calc_key', {'key': '='}, {}, state)
        self.assertTrue(eq['ok'], eq)
        self.assertEqual(eq['result'], '30')

        # Operator chaining right after '=' continues from previous result.
        mod.on_action(None, 'utilpack.calc_key', {'key': '+'}, {}, state)
        mod.on_action(None, 'utilpack.calc_key', {'key': '5'}, {}, state)
        eq2 = mod.on_action(None, 'utilpack.calc_key', {'key': '='}, {}, state)
        self.assertTrue(eq2['ok'], eq2)
        self.assertEqual(eq2['result'], '35')

        # Inline expression evaluator: precedence, unary minus, modulo, unicode operators.
        cases = (
            ('-5 + 12 / 4', '-2'),
            ('17 % 5', '2'),
            ('12 × (4 + 3) ÷ 2', '42'),
            ('-(3.5 + 1.5)', '-5'),
        )
        for expr, expected in cases:
            out = mod.on_action(None, 'utilpack.calc_eval', {'text': expr}, {}, state)
            self.assertTrue(out['ok'], f'{expr}: {out}')
            self.assertEqual(out['result'], expected, expr)

        # Division and modulo by zero handled cleanly.
        for bad in ('9 / 0', '9 % 0'):
            out = mod.on_action(None, 'utilpack.calc_eval', {'text': bad}, {}, state)
            self.assertFalse(out['ok'])
            self.assertIn('zero', out['error'].lower())

        # Reject code injection and disallowed AST nodes.
        injections = (
            "__import__('os').system('id')",
            "open('/etc/passwd').read()",
            '1 + 1; import os',
            '(lambda: 42)()',
            '2 ** 999999',
            'x + 1',
            'True + 1',
            'a.b',
            '[1, 2][0]',
        )
        for payload in injections:
            out = mod.on_action(None, 'utilpack.calc_eval', {'text': payload}, {}, state)
            self.assertFalse(out['ok'], f'Unexpectedly allowed: {payload!r} -> {out}')

        # Backspace, negate, invalid key.
        mod.on_action(None, 'utilpack.calc_key', {'key': 'C'}, {}, state)
        mod.on_action(None, 'utilpack.calc_key', {'key': '4'}, {}, state)
        mod.on_action(None, 'utilpack.calc_key', {'key': '2'}, {}, state)
        self.assertEqual(mod.on_action(None, 'utilpack.calc_key', {'key': 'NEG'}, {}, state)['expr'], '-42')
        self.assertEqual(mod.on_action(None, 'utilpack.calc_key', {'key': 'BS'}, {}, state)['expr'], '-4')
        self.assertFalse(mod.on_action(None, 'utilpack.calc_key', {'key': 'BAD'}, {}, state)['ok'])

    def test_dictionary_lookup_sample_and_fallback(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}

        found = mod.on_action(None, 'utilpack.define', {'text': 'Lucid'}, {}, state)
        self.assertTrue(found['ok'])
        self.assertTrue(found['found'])
        self.assertEqual(found['word'], 'lucid')
        self.assertEqual(found['pos'], 'adjective')
        self.assertTrue(found['definition'])
        self.assertTrue(found['example'])

        empty = mod.on_action(None, 'utilpack.define', {'text': '   '}, {}, state)
        self.assertFalse(empty['ok'])

        missing = mod.on_action(None, 'utilpack.define', {'text': 'zxqwerty'}, {}, state)
        self.assertTrue(missing['ok'])
        self.assertFalse(missing['found'])
        resolved_miss = mod.resolve(None, {}, state)
        self.assertIn('zxqwerty', resolved_miss['dict_definition'])
        self.assertIn('not found', resolved_miss['dict_badge'].lower())

        sample1 = mod.on_action(None, 'utilpack.dict_sample', {}, {}, state)
        sample2 = mod.on_action(None, 'utilpack.dict_sample', {}, {}, state)
        self.assertTrue(sample1['found'] and sample2['found'])
        self.assertNotEqual(sample1['word'], sample2['word'])

    def test_translation_languages_and_broker_threads(self) -> None:
        mod = self.plugin.module
        plugin_threads_before = threading.active_count()
        mod.resolve(None, {}, {})
        mod.on_action(None, 'utilpack.calc_eval', {'text': '6 * 7'}, {}, {})
        mod.on_action(None, 'utilpack.define', {'text': 'lucid'}, {}, {})
        mod.on_action(None, 'utilpack.translate', {'text': 'hello'}, {}, {})
        self.assertEqual(threading.active_count(), plugin_threads_before)

        threads_before_names = {t.name for t in threading.enumerate()}
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                res = broker.perform_widget_action(wid, 'utilpack.translate', {'text': 'Thank you!'})
                self.assertTrue(res['ok'])
                self.assertTrue(res['found'])
                self.assertEqual(res['lang'], 'ES')
                self.assertEqual(res['translation'], 'Gracias')

                seen_langs = {'ES': res['translation']}
                seen_scripts: dict[str, str] = {}
                for _ in range(3):
                    cycled = broker.perform_widget_action(wid, 'utilpack.cycle_lang', {})
                    self.assertTrue(cycled['ok'])
                    seen_langs[cycled['lang']] = cycled['translation']
                    if 'script' in cycled:
                        seen_scripts[cycled['lang']] = cycled['script']
                self.assertEqual(set(seen_langs.keys()), {'ES', 'FR', 'DE', 'JA'})
                self.assertEqual(seen_langs['FR'], 'Merci')
                self.assertEqual(seen_langs['DE'], 'Danke')
                self.assertEqual(seen_langs['JA'], 'Arigatō')
                self.assertEqual(seen_scripts.get('JA'), 'ありがとう')

                # Cycling once more wraps back to ES.
                wrap = broker.perform_widget_action(wid, 'utilpack.cycle_lang', {})
                self.assertEqual(wrap['lang'], 'ES')

                sample = broker.perform_widget_action(wid, 'utilpack.translate_sample', {})
                self.assertTrue(sample['ok'])
                self.assertTrue(sample['found'])

                empty = broker.perform_widget_action(wid, 'utilpack.translate', {'text': ''})
                self.assertFalse(empty['ok'])

                unknown = broker.perform_widget_action(wid, 'utilpack.translate', {'text': 'quantum potato'})
                self.assertTrue(unknown['ok'])
                self.assertFalse(unknown['found'])

                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

        # Verify event-driven plugin spawns no background threads (broker's own
        # socket daemon thread `lumen-widgets-sock` is excluded).
        leaked = [t.name for t in threading.enumerate()
                  if t.name not in threads_before_names and t.name != 'lumen-widgets-sock']
        self.assertEqual(leaked, [])


if __name__ == '__main__':
    unittest.main()
