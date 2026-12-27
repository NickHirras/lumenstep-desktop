# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for App Shortcuts launcher widget."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402


def _collect_actions(node: object, out: list[str]) -> None:
    if isinstance(node, dict):
        act = node.get('action')
        if isinstance(act, str):
            out.append(act)
        for val in node.values():
            _collect_actions(val, out)
    elif isinstance(node, list):
        for item in node:
            _collect_actions(item, out)


class AppShortcutsBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('app-shortcuts')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_metadata_and_contract(self) -> None:
        mod = self.plugin.module
        self.assertEqual(self.manifest['id'], 'app-shortcuts')
        self.assertEqual(self.manifest['category'], 'utilities_ai')
        self.assertEqual(self.manifest['order'], 10)
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'medium')
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['refresh'], {'mode': 'event'})
        self.assertEqual(self.manifest['source'], {'type': 'launcher.shortcuts'})
        self.assertEqual(mod.SOURCE_TYPES, ('launcher.shortcuts',))
        self.assertEqual(mod.ACTION_PREFIXES, ('shortcuts.',))
        self.assertFalse(mod.PRIVATE_SOURCE)
        self.assertEqual(mod.REFRESH_POLICY, {'mode': 'event'})
        self.assertEqual(mod.refresh_policy({}, {}), {'mode': 'event'})
        self.assertIn('launcher.shortcuts', mod.READS)
        self.assertIn('launcher.shortcuts', mod.WAKES)

    def test_no_forbidden_action_prefixes_and_valid_symbols(self) -> None:
        actions: list[str] = []
        _collect_actions(self.manifest['view'], actions)
        self.assertTrue(actions)
        for act in actions:
            low = act.lower()
            for prefix in widgets.FORBIDDEN_ACTION_PREFIXES:
                self.assertFalse(low.startswith(prefix), f'Forbidden action {act!r}')
        self.assertTrue(all(a.startswith('shortcuts.') for a in actions))

        def _check_symbols(node: object) -> None:
            if isinstance(node, dict):
                if node.get('type') == 'symbol':
                    name = node.get('name')
                    self.assertIsInstance(name, str)
                    self.assertFalse(name.startswith('$'), 'Use literal symbols gated by showIf')
                    self.assertIn(name, widgets.ALLOWED_SYMBOLS)
                if 'icon' in node and node['icon'] is not None:
                    self.assertIn(node['icon'], widgets.ALLOWED_SYMBOLS)
                    self.assertFalse(node['icon'].startswith('$'), 'Use literal icons gated by showIf')
                for val in node.values():
                    _check_symbols(val)
            elif isinstance(node, list):
                for item in node:
                    _check_symbols(item)

        _check_symbols(self.manifest['view'])

    def test_16_cell_validation_and_pages(self) -> None:
        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_launch_hook_and_preview_isolation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / 'home'
            home.mkdir()
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            broker.home_dir = home
            calls: list[tuple[str, list[str]]] = []
            broker._launch_desktop_target = lambda cmd, argv: calls.append((cmd, list(argv)))  # type: ignore[method-assign]
            try:
                # Preview mode must NOT spawn target or touch disk persistence.
                prev = broker.perform_widget_action('__preview__:app-shortcuts', 'shortcuts.launch', {'index': 0})
                self.assertTrue(prev['ok'])
                self.assertTrue(prev['preview'])
                self.assertEqual(calls, [])
                persist_path = home / '.local' / 'state' / 'lumenstep' / 'widgets' / 'app-shortcuts.json'
                self.assertFalse(persist_path.exists())
                self.assertEqual(
                    broker._catalog_preview_state['app-shortcuts']['last_launched']['id'], 'files',
                )

                # Placed widget records last_launched and invokes _launch_desktop_target.
                inst = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                res = broker.perform_widget_action(wid, 'shortcuts.launch', {'id': 'calendar'})
                self.assertTrue(res['ok'])
                self.assertTrue(res['launched_live'])
                self.assertEqual(calls, [('lumen-calendar', [])])
                self.assertEqual(broker._placed[wid].state['last_launched']['id'], 'calendar')
                self.assertTrue(persist_path.is_file())
            finally:
                broker.shutdown()

    def test_reorder_move_prev_next_and_swap(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}
        initial = mod.resolve(None, {}, state)
        orig_order = list(initial['tile_order'])
        self.assertEqual(orig_order[:4], ['files', 'mail', 'calendar', 'listen'])

        # Select slot 0 and try move_prev (boundary no-op).
        sel = mod.on_action(None, 'shortcuts.select', {'id': 'files'}, {}, state)
        self.assertTrue(sel['ok'])
        noop = mod.on_action(None, 'shortcuts.move_prev', {}, {}, state)
        self.assertTrue(noop['ok'])
        self.assertFalse(noop['moved'])
        self.assertEqual(noop['tile_order'], orig_order)

        # Move 'files' right twice: index 0 -> 1 -> 2.
        m1 = mod.on_action(None, 'shortcuts.move_next', {}, {}, state)
        self.assertTrue(m1['moved'])
        self.assertEqual(m1['tile_order'][:3], ['mail', 'files', 'calendar'])
        m2 = mod.on_action(None, 'shortcuts.move_next', {}, {}, state)
        self.assertTrue(m2['moved'])
        self.assertEqual(m2['tile_order'][:3], ['mail', 'calendar', 'files'])

        # Move back left once: index 2 -> 1.
        m3 = mod.on_action(None, 'shortcuts.move_prev', {}, {}, state)
        self.assertTrue(m3['moved'])
        self.assertEqual(m3['tile_order'][:3], ['mail', 'files', 'calendar'])

        # Swap indices 0 and 4; stable IDs and deterministic slot_index preserved.
        sw = mod.on_action(None, 'shortcuts.swap', {'from_index': 0, 'to_index': 4}, {}, state)
        self.assertTrue(sw['ok'])
        self.assertTrue(sw['moved'])
        self.assertEqual(sw['tile_order'][0], orig_order[4])
        self.assertEqual(sw['tile_order'][4], 'mail')
        self.assertEqual(set(sw['tile_order']), set(orig_order))
        self.assertEqual([s['slot_index'] for s in sw['slots']], list(range(len(orig_order))))
        self.assertEqual([s['id'] for s in sw['slots']], sw['tile_order'])

        # Invalid swap indices rejected cleanly.
        bad_swap = mod.on_action(None, 'shortcuts.swap', {'from_index': 0, 'to_index': 99}, {}, state)
        self.assertFalse(bad_swap['ok'])

        # Boundary move_next at last slot is a clean no-op.
        mod.on_action(None, 'shortcuts.select', {'index': len(orig_order) - 1}, {}, state)
        noop_end = mod.on_action(None, 'shortcuts.move_next', {}, {}, state)
        self.assertTrue(noop_end['ok'])
        self.assertFalse(noop_end['moved'])

    def test_add_remove_reset_and_forbidden_targets(self) -> None:
        mod = self.plugin.module
        state: dict[str, object] = {}

        # Inline "Label | target" add.
        added = mod.on_action(None, 'shortcuts.add', {'text': 'Docs | lumen-docs'}, {}, state)
        self.assertTrue(added['ok'])
        self.assertEqual(added['tile']['label'], 'Docs')
        self.assertEqual(added['tile']['target'], 'lumen-docs')
        self.assertEqual(added['tile']['icon'], 'folder')
        self.assertEqual(added['tile']['slot_index'], 8)

        # Single label add derives target and uses default_icon setting.
        added2 = mod.on_action(None, 'shortcuts.add', {'text': 'Scratchpad'}, {'default_icon': 'bolt'}, state)
        self.assertTrue(added2['ok'])
        self.assertEqual(added2['tile']['icon'], 'bolt')

        # Forbidden target prefixes rejected cleanly.
        for bad in ('Bad | shell:whoami', 'Bad | exec:ls', 'Bad | bash:id', 'Bad | cmd:dir', 'Bad | mail.send'):
            res_bad = mod.on_action(None, 'shortcuts.add', {'text': bad}, {}, state)
            self.assertFalse(res_bad['ok'], bad)

        # Remove selected removes Scratchpad.
        rem = mod.on_action(None, 'shortcuts.remove_selected', {}, {}, state)
        self.assertTrue(rem['ok'])
        self.assertEqual(rem['removed']['label'], 'Scratchpad')

        # Reset restores defaults.
        rst = mod.on_action(None, 'shortcuts.reset', {}, {}, state)
        self.assertTrue(rst['ok'])
        self.assertEqual(len(rst['tile_order']), 8)
        self.assertEqual(rst['tile_order'][0], 'files')

        # Removing all tiles yields safe empty state.
        for _ in range(8):
            r = mod.on_action(None, 'shortcuts.remove_selected', {}, {}, state)
            self.assertTrue(r['ok'])
        empty_data = mod.resolve(None, {}, state)
        self.assertTrue(empty_data['tiles_empty'])
        self.assertEqual(empty_data['tiles_count'], 0)
        for sz in ('small', 'medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(self.manifest, sz, empty_data, state={'page': page_idx})
                self.assertEqual(solved['errors'], [], f'empty {sz} page {page_idx}: {solved["errors"]}')

    def test_isolated_local_json_persistence(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / 'home'
            home.mkdir()
            persist_path = home / '.local' / 'state' / 'lumenstep' / 'widgets' / 'app-shortcuts.json'

            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            broker.home_dir = home
            try:
                inst = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                broker.perform_widget_action(wid, 'shortcuts.add', {'text': 'Handbook | lumen-help'})
                broker.perform_widget_action(wid, 'shortcuts.swap', {'from_index': 0, 'to_index': 2})
                self.assertTrue(persist_path.is_file())
                saved = json.loads(persist_path.read_text(encoding='utf-8'))
                self.assertEqual(saved['tile_order'][0], 'calendar')
                self.assertEqual(saved['tile_order'][2], 'files')
                self.assertIn('handbook', saved['tile_order'])
            finally:
                broker.shutdown()

            # Fresh broker with empty widget state hydrates from isolated JSON file.
            broker2 = widgets.WidgetBroker(
                widgets_dir=root / 'widgets2', runtime_dir=root / 'run2', personal=False,
            )
            broker2.home_dir = home
            try:
                inst2 = broker2.install_widget(self.manifest, size='large', visibility='desktop')
                wid2 = inst2['widget_id']
                reloaded = mod.resolve(broker2, {}, broker2._placed[wid2].state)
                self.assertEqual(reloaded['tile_order'][0], 'calendar')
                self.assertEqual(reloaded['tile_order'][2], 'files')
                self.assertIn('handbook', reloaded['tile_order'])
            finally:
                broker2.shutdown()

    def test_broker_none_skips_disk_io_and_time_format(self) -> None:
        mod = self.plugin.module
        state = {
            'last_launched': {
                'id': 'files',
                'label': 'Files',
                'target': 'lumen-files',
                'at': '2026-12-25T15:30:00+00:00',
            },
        }
        d12 = mod.resolve(None, {'time_format': '12h'}, state)
        d24 = mod.resolve(None, {'time_format': '24h'}, state)
        self.assertTrue(d12['last_launched_summary'].endswith(('AM', 'PM')))
        self.assertNotIn('AM', d24['last_launched_summary'])
        self.assertNotIn('PM', d24['last_launched_summary'])
        d_off = mod.resolve(None, {'show_last_launched': 'off'}, state)
        self.assertTrue(d_off['last_launched_summary'].startswith('Ready'))


if __name__ == '__main__':
    unittest.main()
