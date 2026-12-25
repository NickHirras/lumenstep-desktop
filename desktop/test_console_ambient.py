# SPDX-License-Identifier: GPL-2.0-or-later
import curses
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_ambient as ambient
import console_tui as tui


class AfterHours(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.state = dict(lines=['Desk'], dnd=False, personal=False, personal_login=False, sharing=False)
        self.enterContext(patch('console_tui.execute', return_value=self.state))
        self.enterContext(patch('console_home.cache_summary'))
        self.fetch = self.enterContext(patch('console_home._fetch', side_effect=lambda k:
            self.state if k == 'status' else dict(counts={'Running': 2, 'Permission': 1})))
        self.screen = Mock()
        self.view = tui.Console(self.screen)
        self.addCleanup(self.view.stop)

    def open(self, name):
        self.view.set_line('/ambient '+name)
        self.view.submit()
        self.assertIsInstance(self.view.panel, ambient.Ambient)
        return self.view.panel

    def frame(self, h=24, w=80):
        rows = ['']*h
        def draw(y, x, text, attr):
            self.assertLess(x+len(text), w)
            rows[y] += text
        self.screen.getmaxyx.return_value = h, w
        self.screen.addstr.side_effect = draw
        self.view.draw()
        return '\n'.join(rows)

    def test_scenes(self):
        panel = self.open('hearth')
        for title in ambient.TITLES:
            self.assertIn(title, self.frame())
            self.assertIn('Sample', self.frame())
            self.frame(12, 33)
            self.assertIn('Enlarge', self.frame(7, 24))
            self.view.key(curses.KEY_RIGHT)
        self.view.key('?')
        self.assertIn('After Hours', self.frame())
        self.view.key('\x1b')
        self.view.key(' ')
        self.assertEqual(panel.next_tick, panel.due)
        self.view.key('f')
        self.assertNotIn('Hearth', self.frame())
        self.view.key('\x1b')
        self.assertIsNone(self.view.panel)

    def test_privacy_and_motion(self):
        panel = self.open('christmas')
        self.assertIn('2 working   Waiting for input 1', self.frame())
        self.state.update(sharing=True, reduced_motion=True)
        panel.due = 0
        panel.refresh()
        self.assertEqual(panel.next_tick, panel.due)
        self.assertIn('Details hidden', self.frame())
        self.assertFalse(panel.samples.series['CPU'])
        self.assertEqual(panel.waiting, 0)
        self.assertEqual(self.fetch.call_args.args, ('status',))

    def test_monitor(self):
        panel = self.open('railway')
        self.assertIn('KiB/s', self.frame())
        self.view.key('\n')
        self.assertEqual(self.view.dashboard.topic, 'status')

    def test_frames(self):
        panel = self.open('campfire')
        a = self.frame()
        panel.t = 48
        self.assertNotEqual(a, self.frame())
        self.view.key('i')
        self.frame()
        self.view.key('i')
        self.assertIn('Story', self.frame())
        self.assertEqual(panel.key(self.view, '\n')[1].line, '/agents')

    def test_sampling_boundaries(self):
        with patch.object(ambient.Samples, 'system') as system, patch.object(ambient.Samples, 'network') as network:
            panel = self.open('hearth')
            system.assert_not_called()
            network.assert_not_called()
            self.state.update(personal_login=True, battery=72, device='example0')
            panel.sample()
            system.assert_called_once_with(72)
            network.assert_called_once_with('example0', False)
            self.assertFalse(panel.samples.series['CPU'])
            self.state.update(sharing=True)
            panel.sample()
            network.assert_called_once()
            self.assertEqual(self.view.delay(visible=False), -1)

    def test_train_keeps_crossing(self):
        track = ambient.Track(0)
        pos, cars = track.train(3, 80, 1024**2)
        self.assertGreater(cars, 1)
        self.assertEqual(track.train(4, 80, 0), (pos+10, cars))
        self.assertIsNone(track.train(23, 80, 0))

    def test_economy(self):
        with patch.dict(os.environ, SSH_CONNECTION='example'):
            panel = self.open('hearth')
            self.assertTrue(panel.economy)
            self.view.key('e')
            self.assertFalse(panel.economy)

    def test_surprises(self):
        for line, index in [('/campfire', 1), ('/letitsnow', 3), ('/fireplace', 0)]:
            self.view.set_line(line)
            self.view.submit()
            self.assertEqual(self.view.panel.index, index)
            self.view.key('q')

    def test_cursor_follows_focus(self):
        workspace = tui.console_tabs.Workspace(self.view)
        self.screen.getmaxyx.return_value = 24, 120
        self.screen.getyx.return_value = 1, 2
        self.open('hearth')
        with patch('curses.curs_set', return_value=2) as cursor:
            workspace.draw_frame()
            self.view.key('?')
            workspace.draw_frame()
            cursor.assert_called_once_with(0)
            workspace.dispatch(curses.KEY_F9)
            workspace.draw_frame()
            cursor.assert_called_with(2)
            workspace.dispatch(curses.KEY_F9)
            workspace.draw_frame()
            cursor.assert_called_with(0)
            workspace.stop()
            cursor.assert_called_with(2)

    def test_unsupported_cursor(self):
        workspace = tui.console_tabs.Workspace(self.view)
        self.screen.getmaxyx.return_value = 24, 80
        self.open('railway')
        with patch('curses.curs_set', side_effect=curses.error) as cursor:
            workspace.draw_frame()
            workspace.draw_frame()
            self.view.key('q')
            workspace.draw_frame()
            cursor.assert_called_once_with(0)
