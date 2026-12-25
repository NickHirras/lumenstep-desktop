# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the shared browser with disposable app and window catalogs."""
import curses
import os
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_lists as lists
import console_plans as plans
from console_dashboard import Dashboard
from console_selection import highlights


class Selection(unittest.TestCase):
    def setUp(self):
        self.apps = [dict(id=app, name='Editor') for app in ('one.desktop', "Two's.desktop", '三.desktop')]
        self.windows = [dict(id=wid, app='Editor', title=str(wid), workspace=1, placement='floating')
                        for wid in (7, 8, 9)]
        self.data = dict(status={}, apps=dict(apps=self.apps), windows=dict(windows=self.windows),
                         workspace=dict(workspaces=[dict(id=1, number=1, name='Main'),
                                                    dict(id=2, number=2, name='Studio')]))
        self.previews = []

    def fetch(self, args):
        if len(args) == 1:
            return self.data[args[0]]
        if args[:2] == ['_plan', 'preview'] or args[:4] == ['windows', 'layout', 'plan-tile', 'preview']:
            self.previews.append(args)
            return dict(revision='sample', lines=['Sample change'])
        self.fail(f'Unexpected dispatch {args}')

    def dashboard(self, topic):
        dash = Dashboard(topic, self.fetch)
        dash.refresh()
        return dash

    def test_navigation_allowlist(self):
        for line in ('/center', '/dev git', '/dev debs', '/dev queue', '/dev ci'):
            self.assertEqual(lists.action_command(line).line, line)
        for line in ('/center extra', '/dev upgrade-local', '/dev git stage', '/dev ci yes', '/dev install'):
            self.assertIsNone(lists.action_command(line))

    def test_unicode_highlights_use_original_offsets(self):
        label = '指南 Straße'
        self.assertEqual([label[a:b] for a, b in highlights(label, 'ss e 指')], ['ß', 'e', '指'])

    def test_card_range_and_keyboard_reversal(self):
        dash = self.dashboard('windows')
        dash.cells = {4: 0, 6: 1, 8: 2}
        event = curses.BUTTON1_DOUBLE_CLICKED | curses.BUTTON_SHIFT
        with patch('curses.getmouse', return_value=(0, 3, 8, 0, event)):
            b = dash.key(curses.KEY_MOUSE)
        self.assertEqual(b.marked_ids, (7, 8, 9))
        b.key(curses.KEY_SR)
        self.assertEqual(b.marked_ids, (7, 8))
        b.click(0, curses.BUTTON_CTRL | curses.BUTTON1_CLICKED)
        self.assertEqual(b.marked_ids, (8,))
        b.click(2, curses.BUTTON3_CLICKED)
        self.assertFalse(b.marked)
        self.assertEqual(b.key('\n'), lists.Command(('windows', 'focus', '@9')))

    def test_card_click_after_refresh_never_uses_old_integer_position(self):
        dash = self.dashboard('windows')
        dash.cells = {4: 0, 6: 1, 8: 2}
        self.windows.reverse()
        dash.refresh()
        with patch('curses.getmouse', return_value=(0, 3, 4, 0, curses.BUTTON3_CLICKED)):
            self.assertIsNone(dash.key(curses.KEY_MOUSE))

    def test_marked_identical_names_use_exact_ids_and_normal_plan_review(self):
        dash = self.dashboard('apps')
        b = lists.Browser(dash.collection(), root=True)
        b.click(1, curses.BUTTON1_CLICKED | curses.BUTTON_CTRL)
        b.click(2, curses.BUTTON1_CLICKED | curses.BUTTON_CTRL)
        self.apps.reverse()
        dash.refresh()
        b.update(dash.collection())
        self.assertEqual(b.selected, '三.desktop')
        self.assertEqual(b.marked_ids, ('三.desktop', "Two's.desktop"))
        self.assertIsNone(b.key('\n'))
        self.assertIsNone(b.key('\t'))
        result = b.key('\n')
        self.assertIsInstance(result, lists.Review)
        proposal = plans.prepare(result.commands, self.fetch)
        self.assertTrue(proposal.ready)
        self.assertEqual(self.previews, [['_plan', 'preview', 'open', '@三.desktop'],
                                         ['_plan', 'preview', 'open', "@Two's.desktop"]])

    def test_two_window_plan_is_one_guarded_step(self):
        b = self.dashboard('windows').key('\x00')
        for key in (curses.KEY_DOWN, '\x00', curses.KEY_RIGHT, *'top'):
            self.assertIsNone(b.key(key))
        result = b.key('\n')
        self.assertTrue(plans.prepare(result.commands, self.fetch).ready)
        self.assertEqual(self.previews, [['windows', 'layout', 'plan-tile', 'preview', '@7', 'top', '@8', 'bottom']])

    def test_larger_window_group_only_drafts_named_move(self):
        b = self.dashboard('windows').key('\x01')
        for key in (curses.KEY_RIGHT, '\n', *'@8', '\n', *'studio'):
            self.assertIsNone(b.key(key))
        self.assertEqual(b.key('\n'), lists.Command(('windows', 'move', '@8', '2'), True))
        self.assertFalse(self.previews)

    def test_no_silent_truncation_of_a_large_app_group(self):
        self.apps.extend(dict(id=f'app-{i}', name='App') for i in range(plans.MAX_STEPS))
        b = lists.Browser(self.dashboard('apps').collection())
        b.key('\x01')
        self.assertEqual(len(b.marked_ids), len(self.apps))
        self.assertFalse(any(isinstance(op, lists.Review) for _, op in b.actions()))

    def test_reused_marked_id_with_different_owner_dismisses_menu(self):
        dash = self.dashboard('windows')
        b = dash.key('\x00')
        for key in (curses.KEY_DOWN, '\x00', curses.KEY_RIGHT):
            b.key(key)
        self.windows[0]['app_id'] = 'another-app'
        dash.refresh()
        b.update(dash.collection())
        self.assertFalse(b.stack)
        self.assertIsNone(b.selected)
        self.assertEqual(b.marked_ids, (8,))
        self.assertIsNone(b.key('\n'))

    def test_in_place_submenu_change_rejects_filtered_action(self):
        children = [('Move', 'old')]
        spec = lists.Collection('Sample', [lists.Item('id', 'Item')], 0,
                                lambda i: [('More', children)])
        b = lists.Browser(spec)
        for key in (curses.KEY_RIGHT, curses.KEY_RIGHT, 'm'):
            b.key(key)
        children[0] = ('Move', 'new')
        b.update(spec)
        self.assertFalse(b.stack)
        self.assertIsNone(b.key('\n'))

    def test_menu_clear_restores_cursor_and_pointer_back_preserves_row_filter(self):
        b = lists.Browser(self.dashboard('apps').collection(), root=True)
        for key in (curses.KEY_DOWN, *'one', curses.KEY_RIGHT, curses.KEY_DOWN, *'open', '\x1b'):
            b.key(key)
        self.assertTrue(b.key('\n').draft)
        with patch('curses.getmouse', return_value=(0, 2, 2, 0, curses.BUTTON1_CLICKED)):
            b.key(curses.KEY_MOUSE)
        self.assertFalse(b.stack)
        self.assertEqual(b.query, 'one')
        b.key('\x1b')
        self.assertEqual(b.selected, "Two's.desktop")

    def test_positional_row_with_new_label_cannot_inherit_a_menu(self):
        def spec(name):
            return lists.Collection('Commands', [lists.Item(0, name)], 0, lambda i: [('Fill', '\t')])
        b = lists.Browser(spec('Original'))
        b.key(curses.KEY_RIGHT)
        b.update(spec('Replacement'))
        self.assertIsNone(b.key('\n'))
        self.assertFalse(b.stack)
