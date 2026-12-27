# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the News & RSS widget."""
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


def _walk_nodes(node):
    if isinstance(node, dict):
        yield node
        for child in node.get('children') or []:
            yield from _walk_nodes(child)
        for page in node.get('pages') or []:
            if isinstance(page, dict):
                yield from _walk_nodes(page.get('view'))


class NewsRssBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('news-rss')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_16_cell_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'news-rss')
        self.assertEqual(self.manifest['name'], 'News & RSS')
        self.assertEqual(self.manifest['category'], 'utilities_ai')
        self.assertEqual(self.manifest['order'], 18)
        self.assertEqual(self.manifest['sizes'], ['medium', 'large', 'wide'])
        self.assertEqual(self.manifest['preferred_size'], 'large')
        self.assertEqual(self.manifest['visibility'], 'desktop')
        self.assertEqual(self.manifest['allowed_visibilities'], ['desktop', 'lock_screen', 'both'])
        self.assertEqual(self.manifest['source']['type'], 'news.rss_digest')
        self.assertIn('news.rss_digest', self.plugin.source_types)
        self.assertIn('newsrss.', self.plugin.action_prefixes)
        self.assertFalse(self.plugin.private_source)

        res = widgets.validate_widget_bundle(self.manifest)
        self.assertTrue(res['valid'], res.get('errors'))
        self.assertEqual(res['cell_count'], 16)
        self.assertLess(res['elapsed_ms'], 100.0)

        for sz in ('medium', 'large', 'wide'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, self.manifest['sample'], state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'{sz} page {page_idx}: {solved["errors"]}')

        # Verify no forbidden actions or standalone dynamic symbol nodes.
        actions: list[str] = []
        for node in _walk_nodes(self.manifest['view']):
            if node.get('type') == 'symbol':
                self.fail('Avoid standalone symbol nodes to prevent Cairo arc artifacts.')
            act = node.get('action')
            if isinstance(act, str):
                actions.append(act)
        for row in self.manifest['sample']['headlines_rows']:
            if isinstance(row.get('action'), str):
                actions.append(row['action'])
        self.assertTrue(actions)
        for act in actions:
            for prefix in widgets.FORBIDDEN_ACTION_PREFIXES:
                self.assertFalse(act.lower().startswith(prefix), f'Forbidden action {act!r}')
            self.assertTrue(act.startswith('newsrss.'), f'Unexpected action {act!r}')

    def test_polled_refresh_policy_and_zero_background_threads(self) -> None:
        mod = self.plugin.module
        expected = {'mode': 'polled', 'interval_seconds': 900, 'coalesce_seconds': 300}
        self.assertEqual(self.manifest['refresh'], expected)
        self.assertEqual(mod.REFRESH_POLICY, expected)
        pol = mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'polled')
        self.assertEqual(pol['interval_seconds'], 900)
        self.assertEqual(pol['coalesce_seconds'], 300)
        self.assertEqual(pol['effective_mode'], 'polled')
        self.assertIn('news.rss_digest', mod.READS)
        self.assertIn('news.rss_digest', mod.WAKES)

        before = {t.ident for t in threading.enumerate()}
        state: dict = {}
        mod.resolve(None, {}, state)
        mod.on_action(None, 'newsrss.cycle_category', {}, {}, state)
        mod.on_action(None, 'newsrss.next_story', {}, {}, state)
        mod.on_action(None, 'newsrss.add_feed', {'text': 'https://example.org/rss.xml'}, {}, state)
        mod.on_action(None, 'newsrss.toggle_feed', {'index': 0}, {}, state)
        mod.on_action(None, 'newsrss.reset_feeds', {}, {}, state)
        after = {t.ident for t in threading.enumerate()}
        self.assertEqual(before, after, 'plugin.py must not spawn background threads')

    def test_category_filtering_and_story_paging_wraparound(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='large', visibility='both')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                w = broker._placed[wid]

                data_all = mod.resolve(broker, {'max_headlines': '4'}, w.state)
                self.assertEqual(data_all['category'], 'All')
                self.assertEqual(data_all['selected_pos'], '1 / 6')
                self.assertEqual(len(data_all['headlines_rows']), 4)

                # Wrap backward from index 0 to index 5.
                prev_res = broker.perform_widget_action(wid, 'newsrss.prev_story', {})
                self.assertTrue(prev_res['ok'])
                self.assertEqual(prev_res['story_index'], 5)
                self.assertEqual(mod.resolve(broker, {}, w.state)['selected_pos'], '6 / 6')

                # Wrap forward from index 5 back to index 0.
                next_res = broker.perform_widget_action(wid, 'newsrss.next_story', {})
                self.assertTrue(next_res['ok'])
                self.assertEqual(next_res['story_index'], 0)

                # Cycle through Tech -> Science -> Design -> All.
                seen_cats: list[str] = []
                for _ in range(4):
                    cyc = broker.perform_widget_action(wid, 'newsrss.cycle_category', {})
                    self.assertTrue(cyc['ok'])
                    seen_cats.append(cyc['category'])
                self.assertEqual(seen_cats, ['Tech', 'Science', 'Design', 'All'])

                # Direct set_category narrows stories and resets story_index.
                bad_cat = broker.perform_widget_action(wid, 'newsrss.set_category', {'category': 'Sports'})
                self.assertFalse(bad_cat['ok'])

                set_res = broker.perform_widget_action(wid, 'newsrss.set_category', {'category': 'Science'})
                self.assertTrue(set_res['ok'])
                sci_data = mod.resolve(broker, {'max_headlines': '4'}, w.state)
                self.assertEqual(sci_data['category'], 'Science')
                self.assertEqual(sci_data['selected_pos'], '1 / 2')
                self.assertEqual(len(sci_data['headlines_rows']), 2)
                self.assertTrue(sci_data['is_cat_science'])
                self.assertFalse(sci_data['is_cat_all'])

                # Lock screen eligibility because PRIVATE_SOURCE is False.
                lock_snap = broker.snapshot_for_lock_screen()
                self.assertEqual([c['widget_id'] for c in lock_snap['widgets']], [wid])
            finally:
                broker.shutdown()

    def test_open_article_https_validation_and_preview_safety(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                launches: list[tuple[str, list[str]]] = []
                broker._launch_desktop_target = lambda cmd, argv: launches.append((cmd, list(argv)))  # type: ignore[method-assign]

                # Reject dangerous / non-HTTPS schemes without launching or mutating state.
                for bad_url in ('javascript:alert(1)', 'file:///etc/passwd', 'http://example.com/a', 'data:text/html,x', 'https://'):
                    res_bad = broker.perform_widget_action(
                        '__preview__:news-rss', 'newsrss.open_article', {'url': bad_url},
                    )
                    self.assertFalse(res_bad['ok'], bad_url)
                self.assertEqual(launches, [])
                pstate = broker._catalog_preview_state.get('news-rss', {})
                self.assertNotIn('last_opened_url', pstate)

                # Catalog preview records last_opened_url/title but MUST NOT launch Browser.
                res_prev = broker.perform_widget_action('__preview__:news-rss', 'newsrss.open_article', {})
                self.assertTrue(res_prev['ok'], res_prev)
                self.assertFalse(res_prev['launched'])
                self.assertEqual(launches, [])
                self.assertTrue(res_prev['last_opened_url'].startswith('https://'))
                self.assertEqual(
                    broker._catalog_preview_state['news-rss']['last_opened_url'],
                    res_prev['last_opened_url'],
                )
                self.assertEqual(
                    broker._catalog_preview_state['news-rss']['last_opened_title'],
                    res_prev['last_opened_title'],
                )

                # Explicit _preview state and is_preview broker flag block launch too.
                s_flag: dict = {'_preview': True}
                r_flag = mod.on_action(broker, 'newsrss.open_article', {}, {}, s_flag)
                self.assertTrue(r_flag['ok'])
                self.assertFalse(r_flag['launched'])
                self.assertEqual(launches, [])

                inst = broker.install_widget(self.manifest, size='large', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']

                broker.is_preview = True  # type: ignore[attr-defined]
                r_bprev = broker.perform_widget_action(wid, 'newsrss.open_article', {})
                self.assertTrue(r_bprev['ok'])
                self.assertFalse(r_bprev['launched'])
                self.assertEqual(launches, [])
                broker.is_preview = False  # type: ignore[attr-defined]

                # Live non-preview placed widget invokes _launch_desktop_target('Browser', [url]).
                r_live = broker.perform_widget_action(wid, 'newsrss.open_article', {'story_id': 'story-2'})
                self.assertTrue(r_live['ok'], r_live)
                self.assertTrue(r_live['launched'])
                self.assertEqual(len(launches), 1)
                self.assertEqual(launches[0][0], 'Browser')
                self.assertEqual(launches[0][1], [r_live['last_opened_url']])
                self.assertTrue(r_live['last_opened_url'].startswith('https://'))
                self.assertEqual(
                    broker._placed[wid].state['last_opened_title'],
                    r_live['last_opened_title'],
                )
            finally:
                broker.shutdown()

    def test_add_toggle_reset_feeds_and_empty_layout(self) -> None:
        mod = self.plugin.module
        state: dict = {}

        # Invalid feed URLs rejected cleanly and surface feed_error.
        for bad in ('', 'javascript:void(0)', 'file:///tmp/feed.xml', 'http://example.org/rss.xml', 'not a url'):
            res = mod.on_action(None, 'newsrss.add_feed', {'text': bad}, {}, state)
            self.assertFalse(res['ok'], bad)
            self.assertTrue(state['feed_error'])

        # Valid https:// feed succeeds, clears error, and duplicate is rejected.
        ok = mod.on_action(None, 'newsrss.add_feed', {'text': 'https://news.example.org/rss.xml'}, {}, state)
        self.assertTrue(ok['ok'], ok)
        self.assertEqual(ok['feeds_count'], 5)
        self.assertEqual(state['feed_error'], '')
        dup = mod.on_action(None, 'newsrss.add_feed', {'text': 'https://NEWS.example.org/rss.xml'}, {}, state)
        self.assertFalse(dup['ok'])

        data_custom = mod.resolve(None, {}, state)
        self.assertEqual(data_custom['feeds_summary'], '5 / 5 feeds active')
        self.assertEqual(len(data_custom['custom_feeds_rows']), 1)

        # Toggle all default feeds off -> graceful empty state that solves cleanly.
        for idx in range(4):
            tog = mod.on_action(None, 'newsrss.toggle_feed', {'index': idx}, {}, state)
            self.assertTrue(tog['ok'])
            self.assertFalse(tog['enabled'])

        empty_data = mod.resolve(None, {}, state)
        self.assertFalse(empty_data['has_stories'])
        self.assertTrue(empty_data['no_stories'])
        self.assertEqual(empty_data['selected_pos'], '0 / 0')
        self.assertEqual(empty_data['headlines_rows'], [])
        self.assertFalse(mod.on_action(None, 'newsrss.open_article', {}, {}, state)['ok'])
        step_empty = mod.on_action(None, 'newsrss.next_story', {}, {}, state)
        self.assertTrue(step_empty['ok'])
        self.assertIsNone(step_empty['story_id'])

        for sz in ('medium', 'large', 'wide'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, empty_data, state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'empty {sz} page {page_idx}: {solved["errors"]}')

        # Reset restores the 4 default feeds and stories.
        rst = mod.on_action(None, 'newsrss.reset_feeds', {}, {}, state)
        self.assertTrue(rst['ok'])
        self.assertEqual(rst['feeds_count'], 4)
        self.assertEqual(mod.resolve(None, {}, state)['selected_pos'], '1 / 6')


if __name__ == '__main__':
    unittest.main()
