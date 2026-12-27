# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Photo Frame slideshow widget."""
from __future__ import annotations

import ast
import base64
from copy import deepcopy
import json
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest

BUNDLE_DIR = Path(__file__).resolve().parent
DESKTOP_DIR = BUNDLE_DIR.parents[1]
if str(DESKTOP_DIR) not in sys.path:
    sys.path.insert(0, str(DESKTOP_DIR))

import testenv  # noqa: E402
testenv.isolate()

import widgets  # noqa: E402

# Valid 1x1 PNG (RGBA) bytes for isolated local photo scanning tests.
_TINY_PNG = base64.b64decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=='
)


def _populate_sample_pictures(pics_dir: Path) -> list[Path]:
    pics_dir.mkdir(parents=True, exist_ok=True)
    first = pics_dir / '01_dawn_ridge.png'
    second = pics_dir / '02_harbor_mist.png'
    sub = pics_dir / 'Trips'
    sub.mkdir(exist_ok=True)
    third = sub / '03_pine_lake.png'
    for img in (first, second, third):
        img.write_bytes(_TINY_PNG)

    # Hidden files, hidden folders, and non-image files must be skipped.
    (pics_dir / '.hidden.png').write_bytes(_TINY_PNG)
    hidden_dir = pics_dir / '.cache'
    hidden_dir.mkdir(exist_ok=True)
    (hidden_dir / 'secret.png').write_bytes(_TINY_PNG)
    (pics_dir / 'notes.txt').write_text('not an image', encoding='utf-8')
    (pics_dir / 'archive.zip').write_bytes(b'PK\x03\x04')

    # Credential-named directory inside Pictures must be skipped.
    ssh_dir = pics_dir / '.ssh'
    ssh_dir.mkdir(exist_ok=True)
    (ssh_dir / 'id_card.png').write_bytes(_TINY_PNG)

    return [first, second, third]


class PhotoFrameSlideshowBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('photo-frame-slideshow')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_layout_matrix(self) -> None:
        self.assertEqual(self.manifest['id'], 'photo-frame-slideshow')
        self.assertNotEqual(self.manifest['id'], 'photo-frame')
        self.assertEqual(self.manifest['source']['type'], 'photos.slideshow')
        self.assertNotEqual(self.manifest['source']['type'], 'files.photos')
        self.assertEqual(self.manifest['category'], 'productivity')
        self.assertEqual(self.manifest['order'], 14)
        self.assertEqual(self.manifest['sizes'], ['small', 'large'])
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertIn('photos.slideshow', self.plugin.source_types)
        self.assertIn('photoframe.', self.plugin.action_prefixes)

        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)
        for sz in ('small', 'large'):
            for page_idx in range(2):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

    def test_private_source_and_lock_screen_rejection(self) -> None:
        mod = self.plugin.module
        self.assertTrue(mod.PRIVATE_SOURCE)
        self.assertTrue(self.plugin.private_source)
        self.assertIn('photos.slideshow', widgets.PLUGIN_REGISTRY.private_sources())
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
                denied = broker.install_widget(self.manifest, size='large', visibility='lock_screen')
                self.assertFalse(denied.get('ok'), denied)
                desktop_inst = broker.install_widget(self.manifest, size='large', visibility='desktop')
                self.assertTrue(desktop_inst['ok'], desktop_inst)
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual(lock_snap['widgets'], [])
            finally:
                broker.shutdown()

    def test_scan_local_photos_and_skip_hidden_or_non_images(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            pics = root / 'Pictures'
            expected = _populate_sample_pictures(pics)

            # Outside symlink must not escape the scanned root.
            outside = root / 'outside.png'
            outside.write_bytes(_TINY_PNG)
            (pics / 'escape.png').symlink_to(outside)

            state = {'_photos_dir': str(pics), 'autoplay': False}
            data = mod.resolve(None, {}, state)
            self.assertTrue(data['is_local_deck'])
            self.assertEqual(data['deck_source'], 'local')
            self.assertEqual(data['slide_count'], len(expected))
            self.assertEqual(Path(data['photo_path']), expected[0].resolve())
            self.assertEqual(data['slide_title'], '01 Dawn Ridge')
            self.assertEqual(data['slide_counter'], '1 / 3')

            # Step through all scanned photos and verify wrap-around.
            r1 = mod.on_action(None, 'photoframe.next', {}, {}, state)
            self.assertTrue(r1['ok'])
            self.assertEqual(r1['slide_index'], 1)
            d1 = mod.resolve(None, {}, state)
            self.assertEqual(Path(d1['photo_path']), expected[1].resolve())

            r2 = mod.on_action(None, 'photoframe.next', {}, {}, state)
            self.assertEqual(r2['slide_index'], 2)
            d2 = mod.resolve(None, {}, state)
            self.assertEqual(Path(d2['photo_path']), expected[2].resolve())

            r3 = mod.on_action(None, 'photoframe.next', {}, {}, state)
            self.assertEqual(r3['slide_index'], 0)

            r_prev = mod.on_action(None, 'photoframe.prev', {}, {}, state)
            self.assertTrue(r_prev['ok'])
            self.assertEqual(r_prev['slide_index'], 2)

            # Layout still passes with real local photo path on both sizes & pages.
            for sz in ('small', 'large'):
                for page_idx in range(2):
                    solved = widgets.solve_widget_layout(
                        self.manifest, sz, d1, state={'page': page_idx},
                    )
                    self.assertEqual(solved['errors'], [], f'local {sz} p{page_idx}: {solved["errors"]}')

    def test_timed_rotation_pause_cadence_and_crossfade(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            pics = Path(td) / 'Pictures'
            _populate_sample_pictures(pics)

            state: dict[str, object] = {
                '_photos_dir': str(pics),
                'slide_index': 0,
                'last_advance_ts': time.time() - 75.0,
            }
            settings = {'autoplay': 'on', 'interval_seconds': '60', 'crossfade': 'on'}

            pol_on = mod.refresh_policy(settings, state)
            self.assertEqual(pol_on['mode'], 'polled')
            self.assertEqual(pol_on['effective_mode'], 'polled')
            self.assertGreaterEqual(pol_on['interval_seconds'], widgets.POLLED_SECONDS_MIN)
            self.assertEqual(pol_on['interval_seconds'], 60)

            # Autoplay advances when now - last_advance_ts >= cadence.
            d_adv = mod.resolve(None, settings, state)
            self.assertEqual(d_adv['slide_index'], 1)
            self.assertEqual(d_adv['transition_state'], 'crossfade')
            self.assertTrue(d_adv['crossfade_on'])
            self.assertEqual(d_adv['transition_seq'], 1)
            self.assertEqual(d_adv['prev_slide_title'], '01 Dawn Ridge')

            # Immediately re-resolving does not double-advance.
            d_hold = mod.resolve(None, settings, state)
            self.assertEqual(d_hold['slide_index'], 1)

            # Pause autoplay -> refresh policy becomes event-only and rotation stops.
            res_pause = mod.on_action(None, 'photoframe.toggle_autoplay', {}, settings, state)
            self.assertTrue(res_pause['ok'])
            self.assertFalse(res_pause['autoplay_on'])
            self.assertEqual(res_pause['refresh_mode'], 'event')
            self.assertEqual(mod.refresh_policy(settings, state)['mode'], 'event')
            self.assertEqual(mod.refresh_policy(settings, state)['effective_mode'], 'event')

            state['last_advance_ts'] = time.time() - 999.0
            d_paused = mod.resolve(None, settings, state)
            self.assertEqual(d_paused['slide_index'], 1)
            self.assertFalse(d_paused['autoplay_on'])
            self.assertTrue(d_paused['autoplay_paused'])

            # Cadence cycling: 60 -> 300 -> 30 -> 60 (all >= POLLED_SECONDS_MIN).
            mod.on_action(None, 'photoframe.toggle_autoplay', {}, settings, state)
            seen: list[int] = []
            for _ in range(3):
                rc = mod.on_action(None, 'photoframe.cycle_interval', {}, settings, state)
                self.assertTrue(rc['ok'])
                self.assertGreaterEqual(rc['interval_seconds'], widgets.POLLED_SECONDS_MIN)
                seen.append(rc['interval_seconds'])
                self.assertEqual(mod.refresh_policy(settings, state)['interval_seconds'], rc['interval_seconds'])
            self.assertEqual(seen, [300, 30, 60])

            # Crossfade toggle flips crossfade_on, transition_state, and transition_label.
            rf_off = mod.on_action(None, 'photoframe.toggle_crossfade', {}, settings, state)
            self.assertTrue(rf_off['ok'])
            self.assertFalse(rf_off['crossfade_on'])
            self.assertEqual(rf_off['transition_state'], 'cut')
            self.assertIn('cut', rf_off['transition_label'].lower())

            d_cut = mod.resolve(None, settings, state)
            self.assertFalse(d_cut['crossfade_on'])
            self.assertEqual(d_cut['transition_state'], 'cut')

            rf_on = mod.on_action(None, 'photoframe.toggle_crossfade', {}, settings, state)
            self.assertTrue(rf_on['crossfade_on'])
            self.assertEqual(rf_on['transition_state'], 'crossfade')

    def test_preview_safety_and_empty_fallback(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            _populate_sample_pictures(home / 'Pictures')

            # broker is None -> skips disk scan, returns curated offline deck.
            d_none = mod.resolve(None, {}, {})
            self.assertTrue(d_none['is_curated_deck'])
            self.assertEqual(d_none['photo_path'], '')
            self.assertEqual(d_none['fallback_icon'], 'photo')
            self.assertEqual(d_none['slide_count'], len(mod.CURATED_SLIDES))

            # Explicit state['_preview'] skips disk scan even when home/Pictures exists.
            class _Broker:
                home_dir = home
                is_preview = False
                _catalog_preview_state: dict[str, dict] = {}

            d_flag = mod.resolve(_Broker(), {}, {'_preview': True})
            self.assertTrue(d_flag['is_curated_deck'])
            self.assertEqual(d_flag['photo_path'], '')

            # broker.is_preview skips disk scan.
            class _PreviewBroker:
                home_dir = home
                is_preview = True
                _catalog_preview_state: dict[str, dict] = {}

            d_bp = mod.resolve(_PreviewBroker(), {}, {})
            self.assertTrue(d_bp['is_curated_deck'])

            # state object registered in _catalog_preview_state skips disk scan.
            shared_state: dict = {}
            cat_broker = _Broker()
            cat_broker._catalog_preview_state = {'photo-frame-slideshow': shared_state}
            d_cat = mod.resolve(cat_broker, {}, shared_state)
            self.assertTrue(d_cat['is_curated_deck'])

            # Empty Pictures directory also falls back gracefully to curated deck.
            empty_dir = home / 'EmptyPictures'
            empty_dir.mkdir()
            d_empty = mod.resolve(_Broker(), {}, {'_photos_dir': str(empty_dir)})
            self.assertTrue(d_empty['is_curated_deck'])
            self.assertEqual(d_empty['fallback_icon'], 'photo')

            # Real broker action dispatch + effective_refresh_policy integration.
            broker = widgets.WidgetBroker(
                widgets_dir=home / 'widgets', runtime_dir=home / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                placed = broker._placed[wid]
                self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'polled')
                res_p = broker.perform_widget_action(wid, 'photoframe.toggle_autoplay', {})
                self.assertTrue(res_p['ok'])
                self.assertEqual(broker.effective_refresh_policy(placed)['effective_mode'], 'event')
                res_n = broker.perform_widget_action(wid, 'photoframe.next', {})
                self.assertTrue(res_n['ok'])
                self.assertEqual(res_n['slide_index'], 1)
            finally:
                broker.shutdown()

    def test_zero_background_threads_and_timer_hygiene(self) -> None:
        mod = self.plugin.module
        before = {t.ident for t in threading.enumerate()}
        state: dict[str, object] = {}
        mod.resolve(None, {}, state)
        mod.on_action(None, 'photoframe.next', {}, {}, state)
        mod.on_action(None, 'photoframe.prev', {}, {}, state)
        mod.on_action(None, 'photoframe.cycle_interval', {}, {}, state)
        mod.on_action(None, 'photoframe.toggle_crossfade', {}, {}, state)
        mod.on_action(None, 'photoframe.toggle_autoplay', {}, {}, state)
        after = {t.ident for t in threading.enumerate()}
        self.assertEqual(before, after)

        src = (BUNDLE_DIR / 'plugin.py').read_text(encoding='utf-8')
        tree = ast.parse(src)
        imported = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    imported.add(alias.name.split('.')[0])
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module.split('.')[0])
        self.assertNotIn('threading', imported)
        self.assertNotIn('GLib', imported)
        self.assertNotIn('time.sleep', src)
        self.assertNotIn('timeout_add', src)
        self.assertNotIn('Timer(', src)


if __name__ == '__main__':
    unittest.main()
