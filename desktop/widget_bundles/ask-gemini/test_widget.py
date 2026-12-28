# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Ask Gemini widget."""
from __future__ import annotations

from copy import deepcopy
import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


def _walk_nodes(node):
    if isinstance(node, dict):
        yield node
        for child in node.get('children') or []:
            yield from _walk_nodes(child)
        for page in node.get('pages') or []:
            if isinstance(page, dict):
                yield from _walk_nodes(page.get('view'))


class _CustomStubProvider:
    model_name = 'Gemini Test Stub'
    status_label = 'Injected'

    def __init__(self) -> None:
        self.calls: list[tuple[str, str, dict | None]] = []

    def query(self, prompt: str, *, mode: str = 'ask', context: dict | None = None) -> dict:
        self.calls.append((prompt, mode, context))
        return {
            'text': f'Custom[{mode}]: {prompt}',
            'model': self.model_name,
            'status': self.status_label,
            'mode': mode,
        }


class AskGeminiBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('ask-gemini')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)
        self.mod = self.plugin.module
        self.addCleanup(self.mod.set_provider, None)

    def test_registration_and_16_cell_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'ask-gemini')
        self.assertEqual(self.manifest['name'], 'Ask Gemini')
        self.assertEqual(self.manifest['category'], 'utilities_ai')
        self.assertEqual(self.manifest['order'], 16)
        self.assertEqual(self.manifest['sizes'], ['medium', 'wide'])
        self.assertEqual(self.manifest['preferred_size'], 'wide')
        self.assertEqual(self.manifest['refresh'], {'mode': 'event'})
        self.assertEqual(self.manifest['source']['type'], 'ai.ask_gemini')
        self.assertIn('ai.ask_gemini', self.plugin.source_types)
        self.assertIn('gemini.', self.plugin.action_prefixes)
        self.assertEqual(self.mod.REFRESH_POLICY, {'mode': 'event'})
        self.assertEqual(self.mod.refresh_policy({}, {})['effective_mode'], 'event')
        self.assertIn('ai.ask_gemini', self.mod.READS)
        self.assertIn('ai.ask_gemini', self.mod.WAKES)

        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('medium', 'wide'):
            for page_idx in range(2):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

        for node in _walk_nodes(self.manifest['view']):
            self.assertNotEqual(node.get('type'), 'symbol', 'Prefer literal icon on text nodes.')
            act = node.get('action')
            if isinstance(act, str):
                for prefix in widgets.FORBIDDEN_ACTION_PREFIXES:
                    self.assertFalse(act.lower().startswith(prefix), f'Forbidden action {act!r}')
                self.assertTrue(act.startswith('gemini.'), f'Unexpected action {act!r}')

    def test_private_source_and_lock_screen_rejection(self) -> None:
        self.assertTrue(self.mod.PRIVATE_SOURCE)
        self.assertTrue(self.plugin.private_source)
        self.assertIn('ai.ask_gemini', widgets.PLUGIN_REGISTRY.private_sources())
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop'])
        self.assertTrue(widgets._widget_is_private(self.manifest))

        for bad_vis in ('lock_screen', 'both'):
            bad = deepcopy(self.manifest)
            bad['visibility'] = bad_vis
            res = widgets.validate_widget_bundle(bad)
            self.assertFalse(res['valid'])
            self.assertTrue(any('Lock Screen' in e['error'] for e in res['errors']), res['errors'])

            bad_allowed = deepcopy(self.manifest)
            bad_allowed['allowed_visibilities'] = ['desktop', bad_vis]
            res2 = widgets.validate_widget_bundle(bad_allowed)
            self.assertFalse(res2['valid'])
            self.assertTrue(any('Lock Screen' in e['error'] for e in res2['errors']), res2['errors'])

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                denied = broker.install_widget(self.manifest, size='wide', visibility='lock_screen')
                self.assertFalse(denied['ok'])
                inst = broker.install_widget(self.manifest, size='wide', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])
            finally:
                broker.shutdown()

    def test_submit_validation_and_quick_actions(self) -> None:
        state: dict = {}
        settings = {'response_style': 'concise', 'max_history': '4'}

        # Empty prompt fails cleanly without mutating history.
        bad = self.mod.on_action(None, 'gemini.submit', {'text': '   \n\t  '}, settings, state)
        self.assertFalse(bad['ok'])
        d_err = self.mod.resolve(None, settings, state)
        self.assertTrue(d_err['has_error'])
        self.assertFalse(d_err['no_error'])
        self.assertEqual(d_err['history_count'], 0)

        for sz in ('medium', 'wide'):
            solved_err = widgets.solve_widget_layout(self.manifest, sz, d_err, state={'page': 0})
            self.assertEqual(solved_err['errors'], [], f'error {sz}: {solved_err["errors"]}')

        # Valid prompt clears error and appends to history.
        ok = self.mod.on_action(None, 'gemini.submit', {'text': 'Plan my sprint review'}, settings, state)
        self.assertTrue(ok['ok'])
        self.assertEqual(ok['history_count'], 1)
        data = self.mod.resolve(None, settings, state)
        self.assertFalse(data['has_error'])
        self.assertEqual(data['last_prompt'], 'Plan my sprint review')
        self.assertIn('Plan my sprint review', data['response_preview'])
        self.assertEqual(data['status_line'], 'Gemini Stub · Offline')

        # All four quick actions work and respect max_history cap.
        for mode in ('summarize', 'draft', 'explain', 'code'):
            res = self.mod.on_action(None, 'gemini.quick_action', {'mode': mode}, settings, state)
            self.assertTrue(res['ok'], res)
            self.assertEqual(res['entry']['mode'], mode)

        bad_mode = self.mod.on_action(None, 'gemini.quick_action', {'mode': 'delete_all'}, settings, state)
        self.assertFalse(bad_mode['ok'])

        d_after = self.mod.resolve(None, settings, state)
        self.assertEqual(d_after['history_count'], 4)
        self.assertEqual(d_after['history_rows'][0]['detail'], 'Code')

        # Clear empties history and preview cleanly.
        cleared = self.mod.on_action(None, 'gemini.clear', {}, settings, state)
        self.assertTrue(cleared['ok'])
        d_empty = self.mod.resolve(None, settings, state)
        self.assertEqual(d_empty['history_count'], 0)
        self.assertFalse(d_empty['has_history'])
        self.assertEqual(d_empty['history_rows'], [])
        for sz in ('medium', 'wide'):
            for page_idx in range(2):
                solved_empty = widgets.solve_widget_layout(
                    self.manifest, sz, d_empty, state={'page': page_idx},
                )
                self.assertEqual(solved_empty['errors'], [], f'empty {sz} p{page_idx}: {solved_empty["errors"]}')

    def test_custom_stub_provider_hook_injection(self) -> None:
        custom = _CustomStubProvider()
        self.assertIsInstance(custom, self.mod.GeminiProvider)
        self.assertIsInstance(self.mod.DefaultStubProvider(), self.mod.GeminiProvider)

        self.mod.set_provider(custom)
        state: dict = {}
        settings = {'response_style': 'detailed', 'max_history': '8'}

        res = self.mod.on_action(None, 'gemini.submit', {'text': 'Check hook'}, settings, state)
        self.assertTrue(res['ok'])
        self.assertEqual(res['response']['text'], 'Custom[ask]: Check hook')
        self.assertEqual(res['response']['model'], 'Gemini Test Stub')
        self.assertEqual(res['response']['status'], 'Injected')
        self.assertEqual(custom.calls[0][0], 'Check hook')
        self.assertEqual(custom.calls[0][1], 'ask')
        self.assertEqual(custom.calls[0][2]['response_style'], 'detailed')

        resolved = self.mod.resolve(None, settings, state)
        self.assertEqual(resolved['response_preview'], 'Custom[ask]: Check hook')
        self.assertEqual(resolved['status_line'], 'Gemini Test Stub · Injected')

    def test_history_persistence_across_broker_reload(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            wdir = root / 'widgets'
            rdir = root / 'run'
            hdir = root / 'home'
            hdir.mkdir()
            broker1 = widgets.WidgetBroker(
                widgets_dir=wdir, runtime_dir=rdir, personal=True,
                secrets=widgets.widget_secrets.MemoryStore(),
            )
            broker1.home_dir = hdir
            try:
                inst = broker1.install_widget(self.manifest, size='wide', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                r1 = broker1.perform_widget_action(wid, 'gemini.submit', {'text': 'Remember launch notes'})
                r2 = broker1.perform_widget_action(
                    wid, 'gemini.quick_action', {'mode': 'summarize', 'text': 'Q4 summary'},
                )
                self.assertTrue(r1['ok'])
                self.assertTrue(r2['ok'])
            finally:
                broker1.shutdown()

            broker2 = widgets.WidgetBroker(
                widgets_dir=wdir, runtime_dir=rdir, personal=True,
                secrets=widgets.widget_secrets.MemoryStore(),
            )
            broker2.home_dir = hdir
            try:
                self.assertIn(wid, broker2._placed)
                w = broker2._placed[wid]
                data = self.mod.resolve(broker2, {}, w.state)
                self.assertEqual(data['history_count'], 2)
                self.assertEqual(data['history_rows'][0]['title'], 'Q4 summary')
                self.assertEqual(data['history_rows'][0]['detail'], 'Summarize')
                self.assertEqual(data['history_rows'][1]['title'], 'Remember launch notes')
            finally:
                broker2.shutdown()

    def test_open_assistant_preview_safety_and_live_broker(self) -> None:
        # broker=None is preview.
        s_none: dict = {'last_prompt': 'Draft release note'}
        r_none = self.mod.on_action(None, 'gemini.open_assistant', {}, {}, s_none)
        self.assertTrue(r_none['ok'])
        self.assertTrue(r_none['preview'])
        self.assertFalse(r_none['launched'])
        self.assertEqual(s_none['last_opened_prompt'], 'Draft release note')

        # Real WidgetBroker preview ('__preview__:ask-gemini') MUST NOT invoke _launch_desktop_target.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            launches: list[tuple[str, list[str]]] = []
            broker._launch_desktop_target = lambda cmd, argv: launches.append((cmd, list(argv)))  # type: ignore[method-assign]
            try:
                # The gallery leaves the card out until it can answer, so there is nothing to preview.
                self.assertFalse(self.plugin.available)
                self.assertFalse(broker.perform_widget_action('__preview__:ask-gemini', 'gemini.submit', {})['ok'])

                # Once it is offered, its preview opens nothing.
                with patch.object(widgets, 'builtin_catalog', return_value=[self.plugin.to_catalog_item()]):
                    broker.perform_widget_action('__preview__:ask-gemini', 'gemini.submit', {'text': 'Preview prompt'})
                    prev = broker.perform_widget_action('__preview__:ask-gemini', 'gemini.open_assistant', {})
                self.assertTrue(prev['ok'], prev)
                self.assertTrue(prev['preview'])
                self.assertFalse(prev['launched'])
                self.assertEqual(launches, [])
                self.assertEqual(
                    broker._catalog_preview_state['ask-gemini']['last_opened_prompt'],
                    'Preview prompt',
                )

                # Explicit state['_preview'] and broker.is_preview flags also suppress launch.
                s_flag: dict = {'_preview': True, 'last_prompt': 'Blocked'}
                r_sflag = self.mod.on_action(broker, 'gemini.open_assistant', {}, {}, s_flag)
                self.assertTrue(r_sflag['preview'])
                self.assertFalse(r_sflag['launched'])
                self.assertEqual(launches, [])

                class _FlagBroker:
                    is_preview = True

                    def _launch_desktop_target(self, cmd: str, argv: list[str]) -> None:
                        launches.append((cmd, list(argv)))

                r_bflag = self.mod.on_action(
                    _FlagBroker(), 'gemini.open_assistant', {'prompt': 'Blocked too'}, {}, {},
                )
                self.assertTrue(r_bflag['preview'])
                self.assertFalse(r_bflag['launched'])
                self.assertEqual(launches, [])

                # Live non-preview placed widget invokes _launch_desktop_target('Assistant', ...).
                inst = broker.install_widget(self.manifest, size='wide', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                broker.perform_widget_action(wid, 'gemini.submit', {'text': 'Live prompt'})
                live = broker.perform_widget_action(wid, 'gemini.open_assistant', {})
                self.assertTrue(live['ok'], live)
                self.assertFalse(live['preview'])
                self.assertTrue(live['launched'])
                self.assertEqual(launches, [('Assistant', ['--prompt', 'Live prompt'])])
                self.assertEqual(broker._placed[wid].state['last_opened_prompt'], 'Live prompt')
            finally:
                broker.shutdown()

    def test_zero_background_threads_and_offline_stub(self) -> None:
        source = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        for forbidden in ('threading', 'timeout_add', 'time.sleep', 'urllib', 'http.client', 'socket', 'requests'):
            self.assertNotIn(forbidden, source)

        before = {t.ident for t in threading.enumerate()}
        state: dict = {}
        self.mod.on_action(None, 'gemini.submit', {'text': 'Check threads'}, {}, state)
        self.mod.on_action(None, 'gemini.quick_action', {'mode': 'explain'}, {}, state)
        self.mod.resolve(None, {}, state)
        self.mod.on_action(None, 'gemini.open_assistant', {}, {}, state)
        self.mod.on_action(None, 'gemini.clear', {}, {}, state)
        after = {t.ident for t in threading.enumerate()}
        self.assertEqual(after, before)


if __name__ == '__main__':
    unittest.main()
