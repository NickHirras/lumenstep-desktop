# SPDX-License-Identifier: GPL-2.0-or-later
"""Contextual requests against a disposable console and compositor snapshots."""
import curses
from dataclasses import replace
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('GtkLayerShell', '0.1')
import console_followup as follow
import console_monitor as monitor
import console_scenes as scenes
import console_tui as tui
from test_console_scenes import window


class Context(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_RUNTIME_DIR=home,
                                     NO_COLOR='1', clear=True))
        self.saved = Path(home)/'lumenstep/scenes.json'
        self.status = dict(lines=['Work'], sharing=False, personal=False, personal_login=False, dnd=False)
        self.windows = [window(1, 'LumenTerminal', pid=12), window(2, pid=21, focused=False)]
        self.apps = [dict(id=name + '.desktop', name=name) for name in ('Terminal', 'Editor', 'Editor Pro')]
        self.ws = Mock(workspaces=[dict(id=32, number=1, name='Work', active=True, windows=2)],
                       active=0, active_id=32, count=1, max_count=8)
        self.sw = Mock()
        self.sw.resolver.display_name.side_effect = lambda app, *_: app.removeprefix('Lumen')
        self.desktop = NS(workspaces=self.ws, switcher=self.sw, capture=NS(locked=lambda: False),
                          file_manager=NS(_session_modal_blocking=lambda: False),
                          settings=NS(appearance=NS(state=dict(mode='dark'))),
                          notifications=NS(private=lambda: self.status['sharing'], dnd=True),
                          tile_pairs=NS(_next_restore_label=lambda: 123))
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=self.fetch))
        self.enterContext(patch('console_tui.execute', side_effect=self.fetch))
        self.model = self.enterContext(patch('console_requests._offer'))
        self.view = tui.Console(Mock())
        self.view.screen.getmaxyx.return_value = 12, 24

    def fetch(self, argv, **options):
        if argv == ['status']:
            return self.status
        if argv == ['apps']:
            return dict(apps=self.apps)
        if argv[0] == 'open':
            return dict(lines=['Opened'])
        result = scenes.handle(self.desktop, argv, self.windows)
        for win, slot in result.pop('_verify', []):
            win.update(tile=slot['tile'], maximized=slot['maximized'])
        return result

    def submit(self, text):
        self.view.set_line(text)
        self.view.submit()

    def select(self):
        self.submit('Show me my open windows')
        follow.remember_results(self.view, self.view.dashboard)
        self.view.dashboard = None

    def run_plan(self, command):
        self.submit(command)
        v = self.view
        planner = v.planner
        self.assertTrue(planner.plan.ready, planner.plan.report())
        self.assertEqual(planner.phase, 'draft')
        v.key('\n')
        self.assertEqual(planner.phase, 'review')
        v.key('y')
        while planner.running:
            planner.future.exception(timeout=2)
            planner.tick(v)
        self.assertEqual(planner.phase, 'done', planner.note)
        self.assertEqual(planner.outcomes[0][0], 'Done')
        v.key('\x1b')
        return planner.plan.steps[0].argv

    def test_window_sequence_and_reviewed_save(self):
        self.select()
        self.windows.reverse()
        self.assertEqual(self.run_plan('Move the second one to the left'), ('windows', 'tile', '@2', 'left'))
        self.assertEqual(self.view.matches.index, 1)
        self.assertEqual(self.run_plan('Put Terminal beside it'), ('windows', 'tile', '@2', 'left', '@1', 'right'))
        self.submit('Save this arrangement as Development')
        self.view.draw()
        self.assertFalse(self.saved.exists())
        self.assertNotIn('Confidential', str(self.view.panel.lines))
        self.view.key('\x1b')
        self.assertFalse(self.saved.exists())
        self.submit('Save this arrangement as Development')
        self.view.key('y')
        self.assertEqual(self.fetch(['scene'])['scenes'], ['Development'])
        self.assertNotIn('Confidential', self.saved.read_text())
        self.model.assert_not_called()

    def test_scene_save_requires_current_layout_login_and_preferences(self):
        self.select()
        for change in (lambda: self.windows[1].update(maximized=True),
                       lambda: setattr(self.sw, 'sock', object()),
                       lambda: setattr(self.desktop.notifications, 'dnd', False)):
            self.submit('Save this arrangement as Test')
            change()
            with self.assertRaisesRegex(ValueError, 'changed'):
                self.view.key('y')
            self.view.key('\x1b')
            self.assertFalse(self.saved.exists())
        self.submit('Save this arrangement as Test')
        self.status['sharing'] = True
        with self.assertRaises(ValueError):
            self.fetch(['scene', 'save', 'Test', '--revision', self.view.panel.revision])
        self.assertFalse(self.saved.exists())

    def test_protected_windows_leave_gaps_and_are_excluded_from_the_scene(self):
        self.windows.insert(1, window(6, 'LumenHidden', private=True, title='Hidden notes'))
        self.select()
        v = self.view
        self.assertNotIn('Hidden', str(v.matches))
        with self.assertRaises(ValueError):
            self.submit('Move the second one to the left')
        self.assertEqual(v.matches.rows[2].id[-1], '@2')
        self.submit('Save this arrangement as Work')
        self.assertNotIn('Hidden', str(v.panel.lines))
        v.key('y')
        self.assertNotIn('Hidden', self.saved.read_text())
        with self.assertRaisesRegex(ValueError, 'already exists'):
            self.submit('Save this arrangement as Work')

    def test_interrupted_or_ambiguous_request_never_saves(self):
        self.select()
        v = self.view
        with self.assertRaises(ValueError):
            self.submit('Save this arrangement as Work and quit')
        self.submit('Save this arrangement as Work')
        v.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(v.read_paste())
        v.matches.expires = 0
        v.advance()
        self.assertIsNone(v.panel)
        self.assertFalse(self.saved.exists())
        self.model.assert_not_called()

    def test_cancel_stale_and_ambiguous_references_do_not_retarget(self):
        v = self.view
        self.select()
        self.submit('Tile the second window right')
        v.key('\x1b')
        self.assertEqual(v.matches.index, 0)
        self.windows.append(window(3, 'LumenEditor'))
        with self.assertRaisesRegex(ValueError, 'Multiple'):
            self.submit('Put Editor next to it')
        self.windows[0]['pid'] += 1
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.submit('Move it left')
        self.assertIsNone(v.matches)
        self.select()
        self.submit('Move the second one left')
        v.key('\n')
        self.windows[1]['pid'] += 1
        v.key('y')
        v.planner.future.exception(timeout=2)
        v.planner.tick(v)
        self.assertEqual(v.planner.phase, 'draft')
        self.assertIn('changed', v.planner.note)
        self.sw.send_command.assert_not_called()
        self.model.assert_not_called()

    def test_map_selection_and_expired_approval(self):
        self.submit('/layout')
        v = self.view
        v.key(curses.KEY_DOWN)
        follow.remember_panel(v, v.panel)
        v.key('\x1b')
        self.submit('Put this window on the right')
        self.assertEqual(v.planner.plan.steps[0].argv, ('windows', 'tile', '@2', 'right'))
        v.key('\n')
        v.matches.expires = 0
        v.key('y')
        v.planner.future.exception(timeout=2)
        v.planner.tick(v)
        self.assertIn('expired', v.planner.note)
        self.sw.send_command.assert_not_called()

    def test_filtered_app_order_and_identity(self):
        self.submit('Show my installed apps')
        v = self.view
        v.browser.filter('Editor')
        v.browser.move(1)
        follow.remember_results(v, v.dashboard, v.browser)
        v.dashboard = v.browser = None
        self.assertIn('2/2', v.matches.hint)
        self.apps.reverse()
        self.submit('Launch it')
        self.assertEqual(v.panel.row.label, 'Editor Pro')
        self.apps[0]['name'] = 'Changed'
        with self.assertRaisesRegex(ValueError, 'changed'):
            v.key('y')
        self.assertFalse(any(c.args[0][0] == 'open' for c in self.rpc.call_args_list))

    def test_memory_question_process_guidance_and_privacy(self):
        v = self.view
        with patch.object(monitor, 'process_rows', side_effect=AssertionError('sample accessed /proc')):
            self.submit("What's using all my memory?")
            self.assertEqual(v.panel.topic, 'memory')
            v.panel.process_rows = sorted(monitor.sample_processes(), key=lambda p: -p.memory)[:5]
            follow.remember_panel(v, v.panel)
            v.key('\x1b')
            self.submit('Tell me more about that process')
            self.assertEqual(v.panel.name, 'LumenShell')
            self.assertIn('Sample', v.panel.tab_title)
            self.assertIn('167 MiB', str(v.panel.lines))
            v.draw()
            v.key('y')
            self.assertIsNotNone(v.panel)
            v.key('\x1b')
            self.submit('Is it safe to close?')
            self.assertIn('Leave it running', str(v.panel.lines))
            self.status['sharing'] = True
            v.private_check = 0
            v.advance()
            self.assertIsNone(v.panel)
            self.assertIsNone(v.matches)
        self.assertNotIn('LumenShell', str(v.rows))
        self.model.assert_not_called()

    def test_process_identity_survives_reranking_but_not_pid_reuse(self):
        self.status.update(personal_login=True)
        processes = monitor.sample_processes()[:2]
        m = NS(mode='processes', index=1, processes=processes)
        follow.remember_results(self.view, NS(topic='status', monitor=m, status=self.status, data=self.status))
        processes.reverse()
        processes[0] = replace(processes[0], memory=128*2**20)
        with patch.object(monitor, 'process_rows', return_value=(processes, {}, '')):
            self.submit('Tell me more about it')
            self.assertIn('128 MiB', str(self.view.panel.lines))
            self.view.key('\x1b')
            with self.assertRaisesRegex(ValueError, 'cannot close'):
                self.submit('Kill that process')
            processes[0] = replace(processes[0], identity=(processes[0].identity[0], 2))
            with self.assertRaisesRegex(ValueError, 'verify'):
                self.submit('Is it safe to close?')
        self.assertIsNone(self.view.matches)
        self.model.assert_not_called()

    def test_process_scope_and_timer_are_rechecked_before_reading(self):
        v = self.view
        m = NS(mode='processes', index=1, processes=monitor.sample_processes())
        dashboard = NS(topic='status', monitor=m, status=self.status, data=self.status)
        with patch.object(monitor, 'process_rows') as read:
            follow.remember_results(v, dashboard)
            self.status['personal_login'] = True
            with self.assertRaisesRegex(ValueError, 'verify'):
                self.submit('Tell me more about it')
            follow.remember_results(v, dashboard)
            v.matches.expires = 0
            with self.assertRaises(ValueError):
                self.submit('Is it safe to close?')
            self.assertIsNone(v.matches)
            read.assert_not_called()
            self.model.assert_not_called()

    def test_explorer_retains_one_checked_file_only(self):
        root = Path(os.environ['HOME'])/'Documents'
        root.mkdir()
        for name in ('one.txt', 'two.txt'):
            (root/name).write_text('test')
        self.submit('/files browse ' + str(root))
        v = self.view
        panel = v.panel
        panel.selected.update(panel.rows)
        follow.remember_panel(v, panel)
        self.assertIsNone(v.matches)
        panel.selected.clear()
        follow.remember_panel(v, panel)
        v.key('\x1b')
        self.submit('Open it')
        self.assertEqual(v.panel.row.label, 'one.txt')
        (root/'one.txt').write_text('replacement')
        with self.assertRaisesRegex(ValueError, 'changed'):
            v.key('y')
