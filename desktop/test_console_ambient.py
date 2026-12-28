# SPDX-License-Identifier: GPL-2.0-or-later
import curses
import os
import re
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import console_ambient as ambient
from console_ambient_fire import Fire
import console_pixels as pixels
import console_tui as tui


class AfterHours(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.state = dict(lines=['Desk'], dnd=False, personal=False, personal_login=False, sharing=False)
        self.enterContext(patch('console_tui.execute', return_value=self.state))
        self.enterContext(patch('console_home.cache_summary'))
        self.agents = dict(counts={'Running': 2, 'Permission': 1})
        self.fetch = self.enterContext(patch('console_home._fetch', side_effect=lambda k:
            self.state if k == 'status' else self.agents))
        self.enterContext(patch.object(ambient, 'SETTLE', 0))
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

    def test_a_moment_is_drawn_once(self):
        # The console wakes for reasons of its own. Time in a scene moves on the scene's clock only,
        # and a wake between two of its frames draws nothing again.
        panel = self.open('railway')
        self.frame()
        with patch.object(panel.stage, 'draw', wraps=panel.stage.draw) as draw:
            first = self.frame()
            self.assertEqual(first, self.frame())
            draw.assert_not_called()
            with patch.object(ambient.time, 'monotonic', return_value=panel.frame-.02):
                was = panel.t
                panel.refresh()
                self.assertEqual(panel.t, was)
                self.assertLessEqual(panel.next_tick, panel.frame)
            with patch.object(ambient.time, 'monotonic', return_value=panel.frame+.01):
                due = panel.frame
                panel.refresh()
                self.assertGreater(panel.t, was)
                self.assertAlmostEqual(panel.frame, due+1/panel.stage.rate)
            self.frame()
            draw.assert_called_once()
            # A key and a new size are answered at once.
            self.view.key('i')
            self.frame()
            self.assertEqual(draw.call_count, 2)
        self.frame(36, 120)
        self.assertEqual(panel.canvas.w, 119)

    def test_scenes_that_cost_more_ask_for_fewer_frames(self):
        rates = {}
        for name in ambient.NAMES:
            panel = self.open(name)
            self.frame()
            rates[name] = panel.stage.rate
            self.view.key('q')
        self.assertEqual((rates['skyline'], rates['christmas'], rates['tux']), (8, 8, 8))
        self.assertTrue(all(8 <= rate <= 14 for rate in rates.values()), rates)

    def test_the_nameboard_stands_clear_of_the_trains(self):
        self.state.update(personal_login=True, device='example0')
        for h, w, name in ((24, 80, 'LUMEN FALLS'), (36, 120, 'LUMEN FALLS'), (55, 200, 'L U M E N     F A L L S')):
            panel = self.open('railway')
            for key in list(panel.samples.series)[-2:]:
                panel.samples.series[key].append(40*1024**2)       # two long trains
            for t in (0, 3, 6, 9, 12, 15):
                panel.t = t
                self.assertIn(name, self.frame(h, w), (h, w, t))
            col, row = panel.stage.name
            self.assertLess(row*8+8, panel.stage.rail-34*panel.stage.k)     # the tallest stack
            self.view.key('q')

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

    def test_rain_falls_without_covering_what_matters(self):
        city = ambient.City(120, 36)
        with patch.object(city, 'rain'):
            dry = city.draw(14).copy()
        wet = dry.copy()
        city.rain(wet, 14)
        drops = [(x, y) for y in range(36) for x in range(120) if wet.rows[y][x] != dry.rows[y][x]]
        self.assertGreater(len(drops), 20)
        for x, y in drops:
            # Only plain cells, so signs, letters and outlines stay whole.
            self.assertIn(dry.rows[y][x], ' ▀')
            self.assertIn(wet.rows[y][x], '╱╵')
        later = dry.copy()
        city.rain(later, 14.2)
        self.assertNotEqual(wet.rows, later.rows)
        again = dry.copy()
        city.rain(again, 14)
        self.assertEqual(wet.rows, again.rows)

    def test_nothing_floats_over_a_camper_at_work(self):
        camp = ambient.Camp(120, 36, False)
        for t in range(1, 40):
            c = camp.draw(t/4, [ambient.Camper('Codex', 0x4FD0B4, 'work', 1)])
            letters = {y for y in range(36) for g in c.rows[y] if pixels._letter(g)}
            self.assertEqual(len(letters), 1)           # the name tag

    def test_an_idle_start_screen_wakes_once_an_hour(self):
        self.view.panel = None
        self.frame(40, 120)
        idle = self.view.delay()
        self.assertFalse(self.view.hourly)              # no picture without color
        with patch('console_tui.remaining', return_value=1200):
            self.view.hourly = True
            self.view.sweep.start = self.view.focus.start = None
            self.assertEqual(self.view.delay(), 1200000 if idle < 0 else min(idle, 1200000))
            self.open('hearth')
            self.frame()
            self.assertFalse(self.view.hourly)

    def test_train_keeps_crossing(self):
        track = ambient.Track(0)
        pos, cars = track.train(3, 80, 1024**2)
        self.assertGreater(cars, 1)
        self.assertEqual(track.train(4, 80, 0), (pos+10, cars))
        self.assertIsNotNone(track.train(21, 80, 0))
        self.assertIsNone(track.train(25, 80, 0))

    def roster(self, *rows):
        self.agents['roster'] = [dict(id=i, name=n, working=w, waiting=q) for i, n, w, q in rows]

    def test_a_camper_for_each_connected_agent(self):
        self.roster(('claude', 'Claude Code', 2, 0), ('codex', 'OpenAI Codex', 0, 1), ('antigravity', 'Google Antigravity', 0, 0),
                    ('grok', 'Grok Build', 0, 0), ('copilot', 'GitHub Copilot', 1, 0), ('custom:1a', 'Aider\x1b[2J and friends', 0, 0),
                    ('local', 'On This Device', 0, 0))
        panel = self.open('campfire')
        self.assertEqual([(who.tag, who.state, who.count) for who in panel.campers], [
            ('Claude', 'work', 2), ('Codex', 'wait', 1), ('Antigravity', 'idle', 0), ('Grok', 'idle', 0),
            ('Copilot', 'work', 1), ('Aider[2J and', 'idle', 0), ('Local', 'idle', 0)])
        self.assertEqual(len({who.ink for who in panel.campers}), 7)
        wide = self.frame(36, 121)
        for tag in ('▸ Claude ×2 ', '? Codex ', '· Antigravity ', '· Grok ', '▸ Copilot ', '· Aider[2J and ', '· Local '):
            self.assertIn(tag, wide)
        self.assertNotIn('tent', wide)
        self.assertIn('▼', wide)
        # A small terminal seats who it can and sends the rest to the tent.
        small = self.frame(24, 61)
        self.assertIn('▸ Claude ×2 ', small)
        self.assertIn(' +4 ', small)
        self.assertNotIn('Local', small)
        self.view.key('i')
        self.view.key('i')
        panel.t = 13
        self.assertIn('Codex > Has anyone seen my context window?   Antigravity > You left it', self.frame(36, 121))
        # Leaving the fire: a seat goes when its agent is disconnected.
        self.roster(('copilot', 'GitHub Copilot', 0, 0))
        panel.sample()
        self.assertEqual([who.tag for who in panel.campers], ['Copilot'])
        self.assertNotIn('Claude', self.frame(36, 121))

    def test_campers_without_a_roster(self):
        # An older shell lists tasks but not who is connected.
        self.agents['threads'] = [dict(provider='codex', state='Running'), dict(provider='codex', state='Permission'),
                                  dict(provider='custom:9', state='Completed'), 'junk', dict(provider=7)]
        panel = self.open('christmas')
        self.assertEqual([(who.tag, who.state, who.count) for who in panel.campers],
                         [('Codex', 'wait', 1), ('Agent', 'idle', 0)])
        self.assertIn('? Codex ', self.frame())
        del self.agents['threads']
        self.agents['roster'] = 'junk'
        panel.sample()
        self.assertEqual([(who.tag, who.state) for who in panel.campers],
                         [('', 'wait'), ('', 'work'), ('', 'work'), ('', 'idle')])
        self.assertIsNone(re.search(r'[▸?·] [A-Z]\w', self.frame()))
        self.agents['counts'] = {'Running': 6}
        panel.sample()
        self.assertEqual(len(panel.campers), 6)

    def test_names_stay_private(self):
        self.roster(('claude', 'Claude Code', 1, 0), ('codex', 'OpenAI Codex', 0, 0))
        panel = self.open('campfire')
        self.assertIn('▸ Claude ', self.frame())
        self.state.update(sharing=True)
        panel.sample()
        self.assertEqual([who.tag for who in panel.campers], ['']*4)
        self.assertNotIn('Claude', self.frame())
        self.state.update(sharing=False)
        self.agents['redacted'] = True
        panel.sample()
        self.assertNotIn('Claude', self.frame())

    def test_every_size(self):
        self.roster(*((f'custom:{i}', f'Agent {i}', i % 2, i % 3 == 0) for i in range(9)))
        panel = self.open('hearth')
        for index in range(len(ambient.NAMES)):
            for h, w in ((12, 33), (13, 200), (24, 80), (60, 40), (41, 131)):
                panel.t += 7.3
                text = self.frame(h, w)
                self.assertEqual(len(text.split('\n')), h)
                for row in text.split('\n'):
                    self.assertEqual(len(row), w-1, (index, h, w))
            self.view.key(curses.KEY_RIGHT)

    def test_palettes(self):
        panel = self.open('railway')
        shown = []
        screen = Mock(wraps=self.screen)
        screen.getmaxyx.side_effect = lambda: self.screen.getmaxyx.return_value
        screen.picture.side_effect = lambda y, x, canvas, grade: shown.append((canvas, grade))
        self.view.palette = Mock(rich=True, light=False)
        for name in pixels.GRADE_NAMES:
            self.view.key('?')
            with patch.object(self.view.palette, 'rich', False):
                self.assertIn('Palette: '+name, self.frame())
            self.view.key('?')
            with patch.object(self.view, 'screen', screen):
                self.view.draw()
            self.view.key('t')
        self.assertEqual(panel.theme, 0)
        self.assertEqual([grade for _, grade in shown], [0, 1, 2, 3])
        self.assertEqual((shown[0][0].w, shown[0][0].h), (80, 24))
        # Amber, Frost and Phosphor each keep to their own ramp.
        for grade, channel in ((1, 0), (2, 2), (3, 1)):
            text = pixels.Painter(True).frame(shown[grade][0], 0, 0, grade)
            for color in re.findall(r'8;2;(\d+);(\d+);(\d+)m', text):
                self.assertEqual(max(map(int, color)), int(color[channel]))

    def test_a_still_picture_holds_until_its_readings_change(self):
        self.state.update(reduced_motion=True)
        for name in ambient.NAMES:
            panel = self.open(name)
            first = self.frame()
            self.assertEqual(first, self.frame(), name)
            self.assertEqual(panel.next_tick, panel.due)
            self.view.key('q')

    def test_fire_follows_load(self):
        def glow(power):
            fire = Fire(24, 14)
            for _ in range(60):
                fire.advance(1/12, power)
            return sum(fire.heat)
        self.assertGreater(glow(1), 1.25*glow(0))
        self.assertGreater(glow(0), 0)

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
