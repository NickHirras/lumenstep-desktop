# SPDX-License-Identifier: GPL-2.0-or-later
"""Run the actual terminal input loop's list routing with a disposable catalog."""
import curses
import os
import tempfile
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_tui import Console
from console_rich import width


class Lists(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                    NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        self.calls = []
        self.status = dict(lines=['Studio'], personal=False, dnd=False)
        self.apps = [dict(name='Notes', id="Alex's Notes.desktop"), dict(name='Notes', id='other.desktop')]
        self.desks = [dict(number=i, id=i+100, name=n, active=i == 1, windows=1)
                      for i, n in enumerate(['Work', 'Studio', 'Workspace 3'], 1)]
        self.windows = [dict(app='Notes', title=title, id=i, workspace=1, focused=i == 7, placement='floating')
                        for i, title in enumerate(['May', 'June', 'July'], 7)]
        self.data = dict(status=self.status, apps=dict(apps=self.apps), windows=dict(windows=self.windows),
                         workspace=dict(workspaces=self.desks))
        self.enterContext(patch('console_tui.execute', self.execute))
        self.view = Console(Mock())

    def execute(self, argv, **kwargs):
        if len(argv) == 1 and argv[0] in self.data:
            return dict(lines=[]) | self.data[argv[0]]
        self.calls.append(argv)
        return dict(lines=['OK'])

    def draw(self, h=22, w=80):
        screen = self.view.screen
        screen.getmaxyx.return_value = h, w
        screen.reset_mock()
        self.view.draw()
        for call in screen.addstr.call_args_list:
            y, x, text, _ = call.args
            self.assertTrue(0 <= y < h and 0 <= x and x+width(text) < w)
        return ' '.join(c.args[2] for c in screen.addstr.call_args_list)

    def open(self, line):
        self.view.set_line(line)
        self.view.submit()
        self.draw()

    def keys(self, *keys):
        for key in keys:
            self.view.key(key)
            self.draw()

    def mouse(self, button, row):
        with patch('curses.getmouse', return_value=(0, 4, row, 0, button)):
            self.keys(curses.KEY_MOUSE)

    def test_focus_and_back(self):
        self.open('/windows')
        self.keys(curses.KEY_DOWN, curses.KEY_RIGHT)
        self.assertIn('Tile left', self.draw())
        self.keys(curses.KEY_LEFT)
        self.assertFalse(self.calls)
        self.keys('\r')
        self.assertEqual(self.calls, [['windows', 'focus', '@8']])
        self.assertIsNone(self.view.dashboard)
        self.assertFalse(self.view.line)

    def test_pinned_count_uses_the_spare_row_and_yields_to_menu(self):
        self.open('/apps')
        pins = Mock()
        pins.hint.return_value = '2 pinned · /context'
        self.view.pins = object()
        with patch.dict(sys.modules, console_pins=pins):
            self.assertIn('2 pinned · /context', self.draw(12, 24))
            self.keys(curses.KEY_RIGHT)
            self.assertNotIn('2 pinned', self.draw())
            pins.hint.return_value = ''
            self.keys(curses.KEY_LEFT)
            self.assertNotIn('2 pinned', self.draw())
        self.assertFalse(self.calls)

    def test_nested_destination_and_refresh(self):
        self.open('/windows')
        self.keys(*'june', curses.KEY_RIGHT, curses.KEY_DOWN, curses.KEY_RIGHT)
        self.assertIn('Studio', self.draw(12, 24))
        self.windows.reverse()
        self.view.refresh_dashboard()
        self.keys(curses.KEY_END, '\n')
        self.assertEqual(self.calls, [['windows', 'move', '@8', '3']])

    def test_live_removal_never_retargets_an_action(self):
        self.open('/windows')
        self.keys('j', curses.KEY_RIGHT, curses.KEY_DOWN)
        self.windows.pop(1)
        self.view.refresh_dashboard()
        self.keys('\n')
        self.assertFalse(self.calls)
        self.assertIn('Select', self.draw())
        self.keys(curses.KEY_DOWN, '\n')
        self.assertEqual(self.calls, [['windows', 'focus', '@9']])

    def test_redaction_dismisses_actions(self):
        self.open('/windows')
        self.keys(*'june', curses.KEY_RIGHT)
        self.status['sharing'] = True
        self.view.refresh_dashboard()
        self.assertNotIn('June', self.draw())
        self.keys('\n')
        self.assertFalse(self.calls)

    def test_duplicate_names_mouse_and_no_match(self):
        self.open('/apps')
        self.keys('z', '\n')
        self.assertIn('No matches', self.draw(12, 24))
        self.keys('\x15')
        self.mouse(curses.BUTTON5_PRESSED, 4)
        self.assertEqual(self.view.browser.selected, 'other.desktop')
        self.mouse(curses.BUTTON1_CLICKED, 4)
        self.assertFalse(self.calls)
        self.mouse(curses.BUTTON1_DOUBLE_CLICKED, 5)
        self.assertEqual(self.calls, [['open', 'other.desktop']])

    def test_apps_draft_and_enter(self):
        self.open('/apps Notes')
        self.keys('\t')
        self.assertFalse(self.calls)
        self.keys('\n')
        self.assertEqual(self.calls, [['open', "Alex's Notes.desktop"]])
        self.open('/apps')
        self.keys(*'other', '\n')
        self.assertEqual(self.calls[-1], ['open', 'other.desktop'])

    def test_workspace_filter_and_edit(self):
        self.open('/workspace list')
        self.keys(*'studio', curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.assertEqual(self.view.line, '/workspace rename 2 ')
        self.assertFalse(self.calls)
        self.open('/workspace')
        self.keys(curses.KEY_END, '\n')
        self.assertEqual(self.calls, [['workspace', 'switch', '3']])

    def test_job_cancel_requires_confirmation(self):
        self.data['jobs'] = dict(jobs=[dict(id='task-1', can_show=True, can_cancel=True, app='Editor',
                                            label='Export', status='Working', percent=None, stopping=False)])
        self.open('/jobs')
        self.keys(curses.KEY_RIGHT, curses.KEY_DOWN, '\n')
        self.assertIsNotNone(self.view.pending)
        self.keys('\x1b')
        self.assertFalse(self.calls)

    def test_command_picker_and_preferences(self):
        self.keys('\x10', *'apps', '\n')
        self.assertEqual(self.view.dashboard.topic, 'apps')
        self.keys('\x1b')
        self.open('/preferences')
        self.keys(*'motion', '\n')
        self.assertEqual(self.view.preferences.menu, 'motion')
        self.keys(curses.KEY_LEFT, curses.KEY_RIGHT, '\x1b', '\x1b')
        self.assertIsNone(self.view.preferences)

    def test_paste_and_completion_never_submit(self):
        self.open('/apps')
        self.view.screen.get_wch.side_effect = iter('[200~Notes\r\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.assertFalse(self.calls)
        self.keys('\x15', '\x1b')
        self.view.set_line('/open ')
        with patch('console_tui.candidates', return_value=['Notes', 'Terminal']):
            self.draw()
            self.keys(curses.KEY_DOWN, '\n')
        self.assertEqual(self.view.line, '/open Terminal ')
        self.assertFalse(self.calls)

    def test_menu_changes_and_repeated_right_cannot_activate(self):
        self.open('/windows')
        self.keys(curses.KEY_RIGHT, curses.KEY_RIGHT, curses.KEY_DOWN, curses.KEY_RIGHT)
        self.assertFalse(self.calls)
        self.desks[1]['name'] = 'Another desk'
        self.view.refresh_dashboard()
        self.keys('\n')
        self.assertFalse(self.calls)
        self.assertIn('Select', self.draw())

    def test_list_results_open_without_tab(self):
        self.data['widgets'] = dict(actions=[('/widgets show Clock', 'Inspect Clock')])
        self.open('/widgets')
        self.keys('\n')
        self.assertEqual(self.calls, [['widgets', 'show', 'Clock']])

    def test_palette_does_not_run_over_a_draft(self):
        self.view.set_line('/draft')
        self.keys('\x10', *'apps', '\n')
        self.assertEqual(self.view.line, '/apps ')
        self.assertIsNone(self.view.dashboard)

    def test_result_actions_filter_and_safe_drafts(self):
        self.view.actions = [('/dev upgrade-local', 'Upgrade packages'), ('/windows', 'Window list')]
        self.keys('\t', *'upgrade', '\n')
        self.assertEqual(self.view.line, '/dev upgrade-local ')
        self.assertFalse(self.calls)
        self.assertIsNone(self.view.pending)

    def test_scrolling_keeps_rows_still_and_track_never_opens(self):
        self.apps[:] = [dict(name=f'App {i:02}', id=f'app{i}.desktop') for i in range(48)]
        self.open('/apps')
        browser = self.view.browser
        self.assertIsNotNone(browser)
        first = browser.cells.copy()
        self.keys(*([curses.KEY_DOWN]*10))
        self.assertEqual(browser.cells, first)
        # A double click on the track is still navigation, even on a short screen.
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 22, 8, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            self.view.key(curses.KEY_MOUSE)
        self.assertEqual(browser.index, len(self.apps)-1)
        self.assertIn('› App 47', self.draw(12, 24))
        self.assertFalse(self.calls)
        self.view.key(curses.KEY_UP)
        self.assertIn('› App 46', self.draw(22, 80))
        self.view.key(curses.KEY_RIGHT)
        self.draw(12, 24)
        self.assertFalse(browser.track)

    def test_context_click_selects_before_showing_actions(self):
        self.open('/apps')
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 5, 5, 0, curses.BUTTON3_CLICKED)):
            self.view.key(curses.KEY_MOUSE)
        self.assertEqual(self.view.browser.index, 1)
        self.assertIn('Actions', self.draw(12, 24))
        self.assertFalse(self.calls)
        self.view.key('\x1b')
        self.assertEqual(self.view.browser.index, 1)

    def test_search_actions_unwinds_one_query_or_menu_at_a_time(self):
        self.open('/windows')
        self.keys(*'june', curses.KEY_RIGHT, *'MOVE wo', curses.KEY_RIGHT, *'studioz', '\n', '\t')
        self.assertIn('No matches', self.draw(12, 24))
        self.assertFalse(self.calls)
        self.keys(curses.KEY_BACKSPACE)
        self.assertIn('Studio', self.draw(12, 24))
        self.assertTrue(any(c.args[2] == 'Studio' and c.args[3] & curses.A_UNDERLINE
                            for c in self.view.screen.addstr.call_args_list))
        self.keys('\x1b')
        self.assertIn('Workspace 3', self.draw())
        self.keys('\x1b')
        self.assertIn('MOVE wo', self.draw())
        self.keys('\x1b', '\x1b')
        self.assertEqual(self.view.browser.query, 'june')
        self.keys('\n')
        self.assertEqual(self.calls, [['windows', 'focus', '@8']])

    def test_filtered_menu_pointer_and_paste(self):
        self.open('/windows')
        self.keys('j', curses.KEY_RIGHT, *'move')
        self.mouse(curses.BUTTON1_DOUBLE_CLICKED, 4)
        self.keys(*'stu')
        self.view.screen.get_wch.side_effect = iter('[200~\ry\r\x1b[201~')
        self.assertTrue(self.view.read_paste())
        self.assertFalse(self.calls)
        self.assertIn('Studio', self.draw())
        self.mouse(curses.BUTTON1_CLICKED, 4)
        self.assertFalse(self.calls)
        self.mouse(curses.BUTTON1_DOUBLE_CLICKED, 4)
        self.assertEqual(self.calls, [['windows', 'move', '@8', '2']])

    def test_search_does_not_hide_changed_actions_from_refresh_checks(self):
        self.open('/windows')
        self.keys(curses.KEY_RIGHT, *'move', '\n', *'studio')
        self.desks.pop()
        self.view.refresh_dashboard()
        self.mouse(curses.BUTTON1_DOUBLE_CLICKED, 4)
        self.keys('\n')
        self.assertIsNone(self.view.browser.selected)
        self.assertFalse(self.calls)

    def test_marked_apps_keep_focus_and_hide_filtered_targets(self):
        self.open('/apps')
        self.keys('\x00', curses.KEY_DOWN, '\x00')
        self.assertIn('2 marked', self.draw(12, 24))
        self.assertEqual(self.view.browser.selected, 'other.desktop')
        self.keys(*'other', curses.KEY_RIGHT)
        self.assertIn('Review launch (1)', self.draw(12, 24))
        self.keys('\x1b', '\x15')
        self.assertEqual(self.view.browser.marked_ids, tuple(app['id'] for app in self.apps))
        self.mouse(curses.BUTTON3_CLICKED, 5)
        self.assertIn('Review launch (2)', self.draw())
        self.keys('\x1b', '\x1b')
        self.assertFalse(self.view.browser.marked)
        self.assertFalse(self.calls)

    def test_marked_app_removed_dismisses_filtered_review(self):
        self.open('/apps')
        self.keys('\x01', curses.KEY_RIGHT, *'launch')
        self.apps.pop()
        self.view.refresh_dashboard()
        self.keys('\n')
        self.assertIsNone(self.view.browser.selected)
        self.assertFalse(self.view.browser.stack)
        self.assertFalse(self.calls)
