# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Sticky Notes widget."""
from __future__ import annotations

from copy import deepcopy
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


class StickyNotesBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('sticky-notes')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_matrix_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'sticky-notes')
        self.assertEqual(self.manifest['name'], 'Sticky Notes')
        self.assertEqual(self.manifest['category'], 'productivity')
        self.assertEqual(self.manifest['order'], 6)
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'medium')
        self.assertEqual(self.manifest['source']['type'], 'notes.sticky')
        self.assertIn('notes.sticky', self.plugin.source_types)
        self.assertIn('sticky.', self.plugin.action_prefixes)

        # Ensure no collision with legacy quick-note template.
        catalog_ids = {item['template_id'] for item in widgets.builtin_catalog()}
        self.assertIn('quick-note', catalog_ids)
        self.assertIn('sticky-notes', catalog_ids)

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

    def test_privacy_gate_and_lock_screen_rejection(self) -> None:
        mod = self.plugin.module
        self.assertTrue(mod.PRIVATE_SOURCE)
        self.assertTrue(self.plugin.private_source)
        self.assertIn('notes.sticky', widgets.PLUGIN_REGISTRY.private_sources())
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

    def test_refresh_policy_and_metadata(self) -> None:
        mod = self.plugin.module
        self.assertEqual(mod.REFRESH_POLICY, {'mode': 'event'})
        pol = mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'event')
        self.assertEqual(pol['effective_mode'], 'event')
        self.assertIn('notes.sticky', mod.READS)
        self.assertIn('notes.sticky', mod.WAKES)

    def test_color_cycle_font_toggle_edit_add_delete(self) -> None:
        mod = self.plugin.module
        state: dict = {}
        settings = {'default_color': 'amber', 'default_font_size': 'compact'}

        initial = mod.resolve(None, settings, state)
        self.assertTrue(initial['has_notes'])
        self.assertEqual(initial['notes_count'], 3)
        self.assertEqual(initial['color_id'], 'amber')
        self.assertTrue(initial['is_amber'])
        self.assertTrue(initial['is_compact_font'])

        # Cycle through every color and wrap back around.
        expected_cycle = ['mint', 'rose', 'slate', 'indigo', 'amber']
        for exp in expected_cycle:
            res = mod.on_action(None, 'sticky.cycle_color', {}, settings, state)
            self.assertTrue(res['ok'])
            self.assertEqual(res['color'], exp)
            data = mod.resolve(None, settings, state)
            self.assertEqual(data['color_id'], exp)
            self.assertTrue(data[f'is_{exp}'])

        # Toggle font size compact -> large -> compact.
        tog1 = mod.on_action(None, 'sticky.toggle_font_size', {}, settings, state)
        self.assertTrue(tog1['ok'])
        self.assertEqual(tog1['font_size'], 'large')
        d_large = mod.resolve(None, settings, state)
        self.assertTrue(d_large['is_large_font'])
        self.assertFalse(d_large['is_compact_font'])
        self.assertEqual(d_large['notes_rows_compact'][0]['detail'], '')
        stress_large = widgets._stress_value(d_large)
        for sz in ('small', 'medium', 'large'):
            for page_idx in range(3):
                solved_l = widgets.solve_widget_layout(
                    self.manifest, sz, stress_large, state={'page': page_idx},
                )
                self.assertEqual(solved_l['errors'], [], f'large stress {sz} p{page_idx}: {solved_l["errors"]}')

        tog2 = mod.on_action(None, 'sticky.toggle_font_size', {}, settings, state)
        self.assertTrue(tog2['ok'])
        self.assertEqual(tog2['font_size'], 'compact')

        # Inline edit validation and save.
        bad_save = mod.on_action(None, 'sticky.save_text', {'text': '   '}, settings, state)
        self.assertFalse(bad_save['ok'])
        d_err = mod.resolve(None, settings, state)
        self.assertTrue(d_err['has_error'])

        ok_save = mod.on_action(None, 'sticky.save_text', {'text': 'Call Maya at 4 PM'}, settings, state)
        self.assertTrue(ok_save['ok'])
        self.assertEqual(ok_save['note']['text'], 'Call Maya at 4 PM')
        d_saved = mod.resolve(None, settings, state)
        self.assertFalse(d_saved['has_error'])
        self.assertEqual(d_saved['note_body'], 'Call Maya at 4 PM')

        # Prev / Next wrap-around.
        nxt = mod.on_action(None, 'sticky.next_note', {}, settings, state)
        self.assertTrue(nxt['ok'])
        self.assertEqual(nxt['active_index'], 1)
        prv = mod.on_action(None, 'sticky.prev_note', {}, settings, state)
        self.assertTrue(prv['ok'])
        self.assertEqual(prv['active_index'], 0)
        prv_wrap = mod.on_action(None, 'sticky.prev_note', {}, settings, state)
        self.assertTrue(prv_wrap['ok'])
        self.assertEqual(prv_wrap['active_index'], 2)

        # Add note via textInput and via blank + New button.
        bad_add = mod.on_action(None, 'sticky.add_note', {'text': '  '}, settings, state)
        self.assertFalse(bad_add['ok'])
        added = mod.on_action(None, 'sticky.add_note', {'text': 'Buy desk lamp'}, settings, state)
        self.assertTrue(added['ok'])
        self.assertEqual(added['count'], 4)
        self.assertEqual(added['active_index'], 0)

        starter = mod.on_action(None, 'sticky.add_note', {}, settings, state)
        self.assertTrue(starter['ok'])
        self.assertEqual(starter['count'], 5)

        # Delete notes down to empty state.
        for expected_left in (4, 3, 2, 1, 0):
            rem = mod.on_action(None, 'sticky.delete_note', {}, settings, state)
            self.assertTrue(rem['ok'])
            self.assertEqual(rem['count'], expected_left)
        rem_empty = mod.on_action(None, 'sticky.delete_note', {}, settings, state)
        self.assertFalse(rem_empty['ok'])

        empty_data = mod.resolve(None, settings, state)
        self.assertFalse(empty_data['has_notes'])
        self.assertEqual(empty_data['notes_rows'], [])
        self.assertEqual(empty_data['notes_count_label'], '0 notes')
        for sz in ('small', 'medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, empty_data, state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'empty {sz} p{page_idx}: {solved["errors"]}')

    def test_local_json_store_save_and_reload(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / 'home'
            store_file = home / '.local' / 'state' / 'lumenstep' / 'widgets' / 'sticky-notes.json'

            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            broker.home_dir = home
            try:
                inst = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                r1 = broker.perform_widget_action(wid, 'sticky.add_note', {'text': 'Pack charger'})
                self.assertTrue(r1['ok'])
                r2 = broker.perform_widget_action(wid, 'sticky.set_color', {'color': 'rose'})
                self.assertTrue(r2['ok'])
                r3 = broker.perform_widget_action(wid, 'sticky.toggle_font_size', {})
                self.assertTrue(r3['ok'])

                self.assertTrue(store_file.is_file(), 'expected sticky-notes.json in isolated home_dir')
                saved = json.loads(store_file.read_text(encoding='utf-8'))
                self.assertEqual(saved['font_size'], 'large')
                self.assertEqual(saved['notes'][0]['text'], 'Pack charger')
                self.assertEqual(saved['notes'][0]['color'], 'rose')

                # Reload from disk into a fresh state dict against the same isolated broker.
                reloaded = mod.resolve(broker, {}, {})
                self.assertEqual(reloaded['note_body'], 'Pack charger')
                self.assertEqual(reloaded['color_id'], 'rose')
                self.assertTrue(reloaded['is_large_font'])

                # Explicit _store_path override works even when broker is None.
                explicit = root / 'custom' / 'notes.json'
                s_override: dict = {'_store_path': str(explicit)}
                r4 = mod.on_action(None, 'sticky.save_text', {'text': 'Isolated override note'}, {}, s_override)
                self.assertTrue(r4['ok'])
                self.assertTrue(explicit.is_file())
                r_re = mod.resolve(None, {}, {'_store_path': str(explicit)})
                self.assertEqual(r_re['note_body'], 'Isolated override note')

                # Private widget stays strictly off Lock Screen snapshot.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual(lock_snap['widgets'], [])
            finally:
                broker.shutdown()

    def test_preview_and_real_home_are_never_written(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            preview_path = root / 'should-not-exist.json'
            state_prev: dict = {'_preview': True, '_store_path': str(preview_path)}
            res = mod.on_action(None, 'sticky.add_note', {'text': 'Preview draft'}, {}, state_prev)
            self.assertTrue(res['ok'])
            self.assertFalse(preview_path.exists())

            # Non-personal broker pointing at real Path.home() must skip disk I/O.
            class _HomeBroker:
                personal = False
                home_dir = Path.home()
                _catalog_preview_state = {}

            self.assertIsNone(mod._store_path(_HomeBroker(), {}))
            self.assertIsNone(mod._store_path(None, {}))


if __name__ == '__main__':
    unittest.main()
