# SPDX-License-Identifier: GPL-2.0-or-later
"""Bundle tests for the Desktop-only Mail Peek widget."""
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

import widgets  # noqa: E402


def _walk_nodes(node):
    if isinstance(node, dict):
        yield node
        for child in node.get('children') or []:
            yield from _walk_nodes(child)
        for page in node.get('pages') or []:
            if isinstance(page, dict):
                yield from _walk_nodes(page.get('view'))


class _LiveMockBroker:
    def __init__(self, *, personal: bool = True, is_preview: bool = False) -> None:
        self.personal = personal
        self.is_preview = is_preview
        self.launches: list[tuple[str, list[str]]] = []

    def _launch_desktop_target(self, cmd_name: str, args: list[str]) -> None:
        self.launches.append((cmd_name, list(args)))


class MailPeekBundleTest(unittest.TestCase):
    def setUp(self) -> None:
        self.manifest = json.loads((BUNDLE_DIR / 'widget.json').read_text(encoding='utf-8'))
        self.plugin = widgets.PLUGIN_REGISTRY.get('mail-peek')
        self.assertIsNotNone(self.plugin)
        self.assertIsNotNone(self.plugin.module)

    def test_registration_and_16_cell_validation(self) -> None:
        self.assertEqual(self.manifest['id'], 'mail-peek')
        self.assertEqual(self.manifest['name'], 'Mail Peek')
        self.assertEqual(self.manifest['category'], 'productivity')
        self.assertEqual(self.manifest['order'], 8)
        self.assertEqual(self.manifest['source']['type'], 'mail.peek')
        self.assertEqual(self.manifest['preferred_size'], 'medium')
        self.assertEqual(self.manifest['sizes'], ['small', 'medium', 'large'])
        self.assertIn('mail.peek', self.plugin.source_types)
        self.assertIn('mail_peek.', self.plugin.action_prefixes)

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
        self.assertIn('mail.peek', widgets.PLUGIN_REGISTRY.private_sources())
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
                denied = broker.install_widget(self.manifest, size='medium', visibility='lock_screen')
                self.assertFalse(denied['ok'])
                inst = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                self.assertEqual(broker.snapshot_for_lock_screen()['widgets'], [])
            finally:
                broker.shutdown()

    def test_refresh_policy_and_zero_forbidden_actions(self) -> None:
        mod = self.plugin.module
        expected = {'mode': 'polled', 'interval_seconds': 300, 'coalesce_seconds': 120}
        self.assertEqual(self.manifest['refresh'], expected)
        self.assertEqual(mod.REFRESH_POLICY, expected)
        pol = mod.refresh_policy({}, {})
        self.assertEqual(pol['mode'], 'polled')
        self.assertEqual(pol['interval_seconds'], 300)
        self.assertEqual(pol['coalesce_seconds'], 120)
        self.assertEqual(pol['effective_mode'], 'polled')
        self.assertIn('mail.peek', mod.READS)
        self.assertIn('mail.peek', mod.WAKES)

        actions: list[str] = []
        for node in _walk_nodes(self.manifest['view']):
            act = node.get('action')
            if isinstance(act, str):
                actions.append(act)
            if node.get('type') == 'symbol':
                self.assertFalse(str(node.get('name', '')).startswith('$'))
        for row in self.manifest['sample']['messages_rows']:
            if isinstance(row.get('action'), str):
                actions.append(row['action'])
        self.assertTrue(actions)
        for act in actions:
            low = act.lower()
            for prefix in widgets.FORBIDDEN_ACTION_PREFIXES:
                self.assertFalse(low.startswith(prefix), f'Forbidden action {act!r}')
            self.assertTrue(act.startswith('mail_peek.'), f'Unexpected action {act!r}')

    def test_unread_filter_and_message_stepping(self) -> None:
        mod = self.plugin.module
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                inst = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                wid = inst['widget_id']
                w = broker._placed[wid]

                data = mod.resolve(broker, {'preview_count': '4', 'time_format': '24h'}, w.state)
                self.assertEqual(data['unread_count'], 3)
                self.assertEqual(data['unread_label'], '3 unread')
                self.assertEqual(len(data['messages_rows']), 4)
                self.assertEqual(data['selected_pos'], '1 / 5')
                self.assertEqual(data['selected_id'], 'msg-1')
                self.assertTrue(data['has_unread'])
                self.assertFalse(data['all_caught_up'])

                # Step forward and wrap backward.
                step1 = broker.perform_widget_action(wid, 'mail_peek.next_message', {})
                self.assertTrue(step1['ok'])
                self.assertEqual(step1['message_id'], 'msg-2')
                data_s1 = mod.resolve(broker, {}, w.state)
                self.assertEqual(data_s1['selected_pos'], '2 / 5')
                self.assertEqual(data_s1['selected_sender'], 'Devon Patel')

                step_back = broker.perform_widget_action(wid, 'mail_peek.prev_message', {})
                self.assertTrue(step_back['ok'])
                self.assertEqual(step_back['message_id'], 'msg-1')
                step_wrap = broker.perform_widget_action(wid, 'mail_peek.prev_message', {})
                self.assertTrue(step_wrap['ok'])
                self.assertEqual(step_wrap['message_id'], 'msg-5')

                # Unread-only filter narrows list to 3 unread items and resets cursor to 0.
                tog = broker.perform_widget_action(wid, 'mail_peek.toggle_unread_only', {})
                self.assertTrue(tog['ok'])
                self.assertTrue(tog['unread_only'])
                filt_data = mod.resolve(broker, {'preview_count': '4'}, w.state)
                self.assertEqual(len(filt_data['messages_rows']), 3)
                self.assertEqual(filt_data['filter_badge'], 'Unread only')
                self.assertEqual(filt_data['selected_pos'], '1 / 3')
                self.assertEqual(filt_data['selected_id'], 'msg-1')
                self.assertTrue(all(r['icon'] == 'mail' for r in filt_data['messages_rows']))

                # Reset filters restores all messages.
                rst = broker.perform_widget_action(wid, 'mail_peek.reset_filters', {})
                self.assertTrue(rst['ok'])
                self.assertFalse(rst['unread_only'])
                self.assertEqual(mod.resolve(broker, {}, w.state)['selected_pos'], '1 / 5')
            finally:
                broker.shutdown()

    def test_read_only_open_hooks_and_preview_safety(self) -> None:
        mod = self.plugin.module
        # Preview / non-personal mock broker records state but MUST NOT launch Mail.
        preview_broker = _LiveMockBroker(personal=False)
        state: dict = {}
        r_inbox = mod.on_action(preview_broker, 'mail_peek.open_inbox', {}, {}, state)
        self.assertTrue(r_inbox['ok'])
        self.assertFalse(r_inbox['launched'])
        self.assertEqual(preview_broker.launches, [])
        self.assertEqual(state['last_opened']['target'], 'inbox')
        self.assertEqual(mod.resolve(preview_broker, {}, state)['last_opened_label'], 'Opened: Inbox')

        # Live personal mock broker records state AND calls _launch_desktop_target('Mail', ...).
        live_broker = _LiveMockBroker(personal=True)
        r_live_inbox = mod.on_action(live_broker, 'mail_peek.open_inbox', {}, {}, state)
        self.assertTrue(r_live_inbox['ok'])
        self.assertTrue(r_live_inbox['launched'])
        self.assertEqual(live_broker.launches[-1], ('Mail', []))

        r_live_msg = mod.on_action(live_broker, 'mail_peek.open_message', {'message_id': 'msg-2'}, {}, state)
        self.assertTrue(r_live_msg['ok'])
        self.assertTrue(r_live_msg['launched'])
        self.assertEqual(live_broker.launches[-1], ('Mail', ['--message', 'msg-2']))
        self.assertEqual(state['last_opened']['message_id'], 'msg-2')
        self.assertEqual(
            mod.resolve(live_broker, {}, state)['last_opened_label'],
            'Opened: Design review notes',
        )

        # Unknown / forbidden actions are rejected or ignored.
        self.assertIsNone(mod.on_action(live_broker, 'mail.send', {}, {}, state))

        # Preview flag or _preview state key also prevents launch even when personal=True.
        flagged_preview = _LiveMockBroker(personal=True, is_preview=True)
        r_prev = mod.on_action(flagged_preview, 'mail_peek.open_message', {}, {}, state)
        self.assertTrue(r_prev['ok'])
        self.assertFalse(r_prev['launched'])
        self.assertEqual(flagged_preview.launches, [])

        r_prev_state = mod.on_action(live_broker, 'mail_peek.open_inbox', {}, {}, {'_preview': True})
        self.assertTrue(r_prev_state['ok'])
        self.assertFalse(r_prev_state['launched'])

        # Real WidgetBroker preview ('__preview__:mail-peek') MUST NOT launch even when personal=True.
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            broker = widgets.WidgetBroker(
                widgets_dir=root / 'widgets', runtime_dir=root / 'run', personal=False,
            )
            try:
                broker.personal = True
                launches: list[tuple[str, list[str]]] = []
                broker._launch_desktop_target = lambda cmd, launch_args: launches.append((cmd, list(launch_args)))

                rp_inbox = broker.perform_widget_action('__preview__:mail-peek', 'mail_peek.open_inbox', {})
                self.assertTrue(rp_inbox['ok'], rp_inbox)
                self.assertFalse(rp_inbox['launched'])
                self.assertEqual(launches, [])
                self.assertEqual(rp_inbox['last_opened']['target'], 'inbox')

                rp_msg = broker.perform_widget_action(
                    '__preview__:mail-peek', 'mail_peek.open_message', {'message_id': 'msg-1'},
                )
                self.assertTrue(rp_msg['ok'], rp_msg)
                self.assertFalse(rp_msg['launched'])
                self.assertEqual(launches, [])
                self.assertEqual(rp_msg['last_opened']['message_id'], 'msg-1')

                # Placed widget on the same personal broker invokes the launch hook.
                inst = broker.install_widget(self.manifest, size='medium', visibility='desktop')
                self.assertTrue(inst['ok'], inst)
                rl_inbox = broker.perform_widget_action(inst['widget_id'], 'mail_peek.open_inbox', {})
                self.assertTrue(rl_inbox['ok'], rl_inbox)
                self.assertTrue(rl_inbox['launched'])
                self.assertEqual(launches, [('Mail', [])])
            finally:
                broker.shutdown()

    def test_empty_inbox_state(self) -> None:
        mod = self.plugin.module
        empty_state: dict = {'messages': []}
        data = mod.resolve(None, {'time_format': '24h'}, empty_state)
        self.assertEqual(data['unread_count'], 0)
        self.assertEqual(data['unread_label'], 'Inbox empty')
        self.assertEqual(data['messages_rows'], [])
        self.assertFalse(data['has_messages'])
        self.assertTrue(data['no_visible_messages'])
        self.assertFalse(data['has_unread'])
        self.assertTrue(data['all_caught_up'])
        self.assertEqual(data['selected_pos'], '0 / 0')

        step = mod.on_action(None, 'mail_peek.next_message', {}, {}, empty_state)
        self.assertTrue(step['ok'])
        self.assertIsNone(step['message_id'])

        open_empty = mod.on_action(None, 'mail_peek.open_message', {}, {}, empty_state)
        self.assertFalse(open_empty['ok'])

        for sz in ('small', 'medium', 'large'):
            for page_idx in range(3):
                solved = widgets.solve_widget_layout(
                    self.manifest, sz, data, state={'page': page_idx},
                )
                self.assertEqual(solved['errors'], [], f'empty {sz} page {page_idx}: {solved["errors"]}')


if __name__ == '__main__':
    unittest.main()
