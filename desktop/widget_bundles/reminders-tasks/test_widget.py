# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Reminders & Tasks widget."""
from __future__ import annotations

from copy import deepcopy
from datetime import date, timedelta
import json
from pathlib import Path
import stat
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


class RemindersTasksBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('reminders-tasks')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'reminders-tasks')
        self.assertEqual(self.manifest['name'], 'Reminders & Tasks')
        self.assertEqual(self.manifest['category'], 'productivity')
        self.assertEqual(self.manifest['order'], 7)
        self.assertEqual(self.manifest['sizes'], ['medium', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertEqual(self.manifest['source']['type'], 'tasks.reminders')
        self.assertEqual(self.manifest['refresh'], {'mode': 'event'})
        self.assertIn('tasks.reminders', self.plugin.source_types)
        self.assertIn('reminders.', self.plugin.action_prefixes)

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

    def test_privacy_gate_and_lock_screen_rejection(self) -> None:
        mod = self.plugin.module
        self.assertTrue(mod.PRIVATE_SOURCE)
        self.assertTrue(self.plugin.private_source)
        self.assertIn('tasks.reminders', widgets.PLUGIN_REGISTRY.private_sources())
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
        self.assertIn('tasks.reminders', mod.READS)
        self.assertIn('tasks.reminders', mod.WAKES)

    def test_toggle_priority_filter_and_clear_done(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            broker.home_dir = root / 'home'
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                w = broker._placed[wid]

                initial = mod.resolve(broker, {}, w.state)
                self.assertEqual(initial['total_count'], 5)
                self.assertEqual(initial['open_count'], 4)
                self.assertEqual(initial['done_count'], 1)
                self.assertEqual(initial['overdue_count'], 1)
                self.assertTrue(initial['has_overdue'])
                self.assertTrue(initial['task_1_is_overdue'])
                self.assertEqual(initial['task_1_priority_label'], 'High')

                # Completion toggle flips task t-1 done -> reopened.
                tog = broker.perform_widget_action(wid, 'reminders.toggle_task', {'id': 't-1'})
                self.assertTrue(tog['ok'])
                self.assertTrue(tog['done'])
                after_tog = mod.resolve(broker, {}, w.state)
                self.assertEqual(after_tog['open_count'], 3)
                self.assertEqual(after_tog['done_count'], 2)
                self.assertEqual(after_tog['overdue_count'], 0)

                reopen = broker.perform_widget_action(wid, 'reminders.toggle_task', {'id': 't-1'})
                self.assertTrue(reopen['ok'])
                self.assertFalse(reopen['done'])

                # Missing ID fails cleanly.
                bad_tog = broker.perform_widget_action(wid, 'reminders.toggle_task', {'id': 'nope'})
                self.assertFalse(bad_tog['ok'])

                # Priority cycles high -> medium -> low -> high.
                c1 = broker.perform_widget_action(wid, 'reminders.cycle_priority', {'id': 't-1'})
                self.assertEqual((c1['ok'], c1['priority']), (True, 'medium'))
                c2 = broker.perform_widget_action(wid, 'reminders.cycle_priority', {'id': 't-1'})
                self.assertEqual((c2['ok'], c2['priority']), (True, 'low'))
                c3 = broker.perform_widget_action(wid, 'reminders.cycle_priority', {'id': 't-1'})
                self.assertEqual((c3['ok'], c3['priority']), (True, 'high'))

                # Hide-done filter hides completed items from Tasks slots.
                f_on = broker.perform_widget_action(wid, 'reminders.toggle_hide_done', {})
                self.assertTrue(f_on['ok'])
                self.assertTrue(f_on['hide_done'])
                filtered = mod.resolve(broker, {}, w.state)
                self.assertTrue(filtered['hide_done'])
                self.assertTrue(all(not filtered[f'task_{i}_done'] for i in range(1, 5)))

                # Clear-completed removes completed items.
                clr = broker.perform_widget_action(wid, 'reminders.clear_done', {})
                self.assertTrue(clr['ok'])
                self.assertEqual(clr['removed'], 1)
                self.assertEqual(clr['remaining'], 4)
                after_clr = mod.resolve(broker, {}, w.state)
                self.assertFalse(after_clr['has_done'])
                self.assertEqual(after_clr['done_rows'], [])

                # Second clear reports 0 removed cleanly.
                clr2 = broker.perform_widget_action(wid, 'reminders.clear_done', {})
                self.assertTrue(clr2['ok'])
                self.assertEqual(clr2['removed'], 0)

                # Private widget stays off Lock Screen snapshot.
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])
            finally:
                broker.shutdown()

    def test_quick_add_shorthand_and_validation(self) -> None:
        mod = self.plugin.module
        today = date.today()
        tmrw = (today + timedelta(days=1)).isoformat()
        state: dict = {}

        # Empty or tag-only strings fail cleanly.
        for bad_text in ('', '   ', '!high @tomorrow'):
            res_bad = mod.on_action(None, 'reminders.add_task', {'text': bad_text}, {}, state)
            self.assertFalse(res_bad['ok'], bad_text)
            self.assertTrue(state.get('feedback'))

        # Shorthand tags parse cleanly and strip from title.
        r1 = mod.on_action(None, 'reminders.add_task', {'text': 'Ship docs !high @tomorrow'}, {}, state)
        self.assertTrue(r1['ok'])
        self.assertEqual(r1['task']['title'], 'Ship docs')
        self.assertEqual(r1['task']['priority'], 'high')
        self.assertEqual(r1['task']['due'], tmrw)
        self.assertFalse(r1['task']['done'])

        r2 = mod.on_action(None, 'reminders.add_task', {'text': '!low Water plants @today'}, {}, state)
        self.assertTrue(r2['ok'])
        self.assertEqual(r2['task']['title'], 'Water plants')
        self.assertEqual(r2['task']['priority'], 'low')
        self.assertEqual(r2['task']['due'], today.isoformat())

        r3 = mod.on_action(None, 'reminders.add_task', {'text': 'Quarterly review !med @2027-01-15'}, {}, state)
        self.assertTrue(r3['ok'])
        self.assertEqual(r3['task']['title'], 'Quarterly review')
        self.assertEqual(r3['task']['priority'], 'medium')
        self.assertEqual(r3['task']['due'], '2027-01-15')

        # Feedback state still solves cleanly across both declared sizes and all pages.
        resolved = mod.resolve(None, {}, state)
        self.assertTrue(resolved['has_feedback'])
        for sz in ('medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, resolved, state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'feedback {sz} p{page_idx}: {solved["errors"]}')

    def test_isolated_json_persistence_and_preview_skip(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / 'home'
            store_file = home / '.local' / 'state' / 'lumenstep' / 'widgets' / 'reminders-tasks.json'

            class _FakeBroker:
                home_dir = home
                personal = True

            # Read-only resolve must not create a file on disk.
            data0 = mod.resolve(_FakeBroker(), {}, {})
            self.assertEqual(data0['total_count'], 5)
            self.assertFalse(store_file.exists())

            # Action writes isolated private JSON file under broker.home_dir.
            s1: dict = {}
            added = mod.on_action(_FakeBroker(), 'reminders.add_task', {'text': 'Pack bags !high @tomorrow'}, {}, s1)
            self.assertTrue(added['ok'])
            self.assertTrue(store_file.is_file())
            self.assertEqual(stat.S_IMODE(store_file.stat().st_mode), 0o600)

            # New empty state reads back persisted tasks & hide_done.
            mod.on_action(_FakeBroker(), 'reminders.toggle_hide_done', {}, {}, s1)
            reloaded = mod.resolve(_FakeBroker(), {}, {})
            self.assertTrue(reloaded['hide_done'])
            self.assertEqual(reloaded['total_count'], 6)
            titles = [reloaded[f'task_{i}_title'] for i in range(1, 5)]
            self.assertIn('Pack bags', titles)

            # Explicit state['_store_path'] isolates tests cleanly.
            alt_store = root / 'custom-store.json'
            s_alt: dict = {'_store_path': str(alt_store)}
            mod.on_action(_FakeBroker(), 'reminders.add_task', {'text': 'Custom path task !low'}, {}, s_alt)
            self.assertTrue(alt_store.is_file())
            reloaded_alt = mod.resolve(_FakeBroker(), {}, {'_store_path': str(alt_store)})
            self.assertEqual(reloaded_alt['total_count'], 6)
            self.assertTrue(any(
                reloaded_alt[f'task_{i}_title'] == 'Custom path task' for i in range(1, 5)
            ))

            # Clearing all tasks persists empty list without resurrecting defaults.
            s_empty: dict = {'_store_path': str(root / 'empty.json'), 'tasks': [
                {'id': 'only', 'title': 'Solo task', 'priority': 'low', 'due': '', 'done': True},
            ]}
            mod.on_action(_FakeBroker(), 'reminders.clear_done', {}, {}, s_empty)
            after_empty = mod.resolve(_FakeBroker(), {}, {'_store_path': str(root / 'empty.json')})
            self.assertEqual(after_empty['total_count'], 0)
            self.assertTrue(after_empty['visible_empty'])
            for sz in ('medium', 'large'):
                for page_idx in range(3):
                    solved = widgets.solve_widget_layout(
                        self.manifest, sz, after_empty, state={'page': page_idx},
                    )
                    self.assertEqual(solved['errors'], [], f'empty {sz} p{page_idx}: {solved["errors"]}')

            # Preview mode and broker=None skip disk writes entirely.
            preview_path = root / 'preview-must-not-exist.json'
            s_prev: dict = {'_preview': True, '_store_path': str(preview_path)}
            mod.on_action(_FakeBroker(), 'reminders.add_task', {'text': 'Preview only'}, {}, s_prev)
            self.assertFalse(preview_path.exists())

            none_path = root / 'none-must-not-exist.json'
            s_none: dict = {'_store_path': str(none_path)}
            mod.on_action(None, 'reminders.add_task', {'text': 'Memory only'}, {}, s_none)
            self.assertFalse(none_path.exists())


if __name__ == '__main__':
    unittest.main()
