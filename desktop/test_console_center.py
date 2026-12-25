# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise Center against a disposable home and synthetic console services."""
import curses
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_activity as activity
from console_art import Palette
import console_center as center
import console_lists as lists
from console_rich import width


class CenterTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_CONFIG_HOME=root, XDG_STATE_HOME=root,
                                     XDG_RUNTIME_DIR=root, LUMEN_MCP_SESSION_TOKEN='', NO_COLOR='1'))
        self.path = Path(root)/'lumenstep/console/center.json'
        self.view = SimpleNamespace(screen=Mock(), palette=Palette('mono'), activity=[])
        self.state = dict(sharing=False, personal_login=False, workspace='Studio', window_count=2, job_count=1)
        self.sources = dict(status=self.state, windows=dict(windows=[
            dict(title='Do not show', app_id='web', app='Browser', private=True, workspace=2),
            dict(title='Field notes', app_id='editor', app='Editor', focused=True, workspace=1)]),
            workspace=dict(workspaces=[dict(name='Studio', windows=1, active=True), dict(name='Writing', windows=1)]),
            jobs=dict(jobs=[dict(id='abcd12-42', label='Print booklet', percent=58)]),
            agents=dict(counts={'Permission': 1}, threads=[
                dict(id='t-abcdef00', title='Map trails', running=True, state='Permission')]))
        self.fetch = self.enterContext(patch('console_cli.execute', side_effect=lambda a: self.sources[a[0]]))
        self.upcoming = center.start.upcoming
        self.calendar = self.enterContext(patch.object(center.start, 'upcoming', return_value=[
            ('Studio visit', 'Today 14:30', 1), ('Lunch', 'Tomorrow 12:00', 2)]))
        self.queue = self.enterContext(patch.object(center, 'jobs_summary', return_value=['Packages · 2 queued']))
        self.clock = self.enterContext(patch('console_center.time.monotonic', return_value=100))
        self.system = self.enterContext(patch.object(center.Samples, 'system', autospec=True, side_effect=AssertionError))
        self.network = self.enterContext(patch.object(center.Samples, 'network', autospec=True, side_effect=AssertionError))
        activity.record(self.view, ['theme', 'dark'], {'before': 'light', 'undo': 'private-token'})

    def render(self, panel, h=26, w=100):
        cells = [[' ']*w for _ in range(h)]
        def put(y, x, value, style):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x+width(value), w, (w, h, x, value))
            self.assertTrue(value.isprintable())
            if isinstance(style, str):
                self.assertIn(style, self.view.palette.styles)
            for ch in value:
                cells[y][x] = ch
                if width(ch) == 2:
                    cells[y][x+1] = ''
                x += width(ch)
        panel.draw(self.view, put, h, w)
        if panel.cells:
            self.assertIn(panel.selected, [section for hits in panel.cells.values() for _, _, section in hits])
        return '\n'.join(''.join(row).rstrip() for row in cells)

    def test_cards_and_no_io_while_painting(self):
        panel = center.Center(self.view, [])
        self.fetch.reset_mock()
        screen = self.render(panel)
        for word in ('Sample charts', 'CPU', 'Memory', 'Network', 'Battery', '▃', 'Field notes', 'Studio',
                     'Print booklet', '58%', 'Map trails', 'Permission', 'Packages', 'Studio visit',
                     'Appearance', 'Undo available'):
            self.assertIn(word, screen)
        self.assertNotIn('Do not show', screen)
        self.assertNotIn('private-token', repr(panel.cards))
        self.assertNotIn('Field notes', repr(panel.collection()))
        for w, h in ((24, 12), (32, 20), (77, 18), (78, 12), (80, 24), (120, 32), (200, 42)):
            for key in (curses.KEY_END, curses.KEY_HOME, *([curses.KEY_DOWN]*6)):
                panel.key(self.view, key)
                self.assertIn('›', self.render(panel, h, w))
        self.fetch.assert_not_called()
        self.calendar.assert_called_once()
        self.queue.assert_called_once_with(self.view)
        self.assertFalse(self.path.exists())
        panel.close()
        self.assertIsNone(panel.next_tick)
        self.assertFalse(panel.cards or panel.cells or panel.samples.series['CPU'])

    def test_measured_jobs_and_activity_outcomes_survive_without_color(self):
        activity.build(self.view, 'packages', 0)
        activity.build(self.view, 'build', 1)
        panel = center.Center(self.view, [])
        screen = self.render(panel, 34, 100)
        for label in ('✓ Completed', '× Failed', '! Permission', '58%'):
            self.assertIn(label, screen)
        line = next(line for line in screen.splitlines() if 'Print booklet' in line)
        self.assertIn('██', line)
        panel.selected = 'jobs'
        self.assertIn('58%', self.render(panel, 12, 24))
        job = self.sources['jobs']['jobs'][0]
        for change, label in ((dict(stopping=True), 'Canceling'),
                              (dict(stopping=False, percent=None, app='50%'), '50%')):
            job.update(change)
            panel.key(self.view, '\x12')
            line = next(line for line in self.render(panel, 34, 100).splitlines() if 'Print booklet' in line)
            self.assertIn(label, line)
            self.assertNotIn('██', line)

    def test_personal_counters_gaps_battery_and_privacy_reset(self):
        def system(samples, battery):
            for key, value in [('CPU', 25 if samples.cpu else None), ('Memory', 60), ('Battery', battery)]:
                samples.series[key].append(value)
            samples.cpu = True
        def network(samples, device, wireless):
            self.assertEqual(device, 'test-device')
            samples.series['↓ Down'].append(2048)
            samples.series['↑ Up'].append(12)
        self.system.side_effect, self.network.side_effect = system, network
        self.state.update(personal_login=True, device='test-device', battery=None)
        panel = center.Center(self.view, [])
        self.assertNotIn('Battery', self.render(panel))
        self.assertIn('—', self.render(panel))
        self.state['battery'] = 0
        panel.refresh()
        screen = self.render(panel)
        for text in ('25%', '60%', 'Battery', '0%', '2.0 KiB/s'):
            self.assertIn(text, screen)
        self.assertNotIn('Sample', screen)
        self.state.update(sharing=True, presentation=['dashboards', 'titles'])
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertIn('Hidden while sharing', self.render(panel))
        self.assertIsNone(panel.collection())
        self.assertFalse(panel.cards or panel.cells or panel.samples.series['CPU'])
        self.state.update(sharing=False)
        panel.refresh()
        self.assertEqual(list(panel.samples.series['CPU']), [None])
        self.state.update(personal_login=False)
        panel.refresh()
        self.assertTrue(panel.hidden)
        panel.refresh()
        self.assertIn('Sample charts', self.render(panel))
        self.assertEqual(self.system.call_count, 3)

    def test_privacy_during_reads_and_recovery(self):
        panel = center.Center(self.view, [])
        self.calendar.side_effect = lambda: self.state.update(sharing=True) or []
        panel.key(self.view, '\x12')
        self.assertTrue(panel.hidden)
        self.assertFalse(panel.cards or panel.cells)
        self.state.update(sharing=False)
        self.calendar.side_effect = None
        self.sources['agents']['redacted'] = True
        panel.refresh()
        self.assertTrue(panel.hidden)
        self.sources['agents'].pop('redacted')
        for state in ({}, dict(sharing=False, locked=True), dict(sharing=False, offline=True)):
            self.sources['status'] = state
            panel.refresh()
            self.assertIsNone(panel.collection())
        self.sources['status'] = self.state
        panel.refresh()
        self.assertIn('Field notes', self.render(panel))
        self.fetch.side_effect = OSError('private error')
        panel.refresh()
        self.assertNotIn('private', self.render(panel))
        self.assertFalse(panel.cards)

    def test_cadence_hidden_sources_and_missing_queue(self):
        panel = center.Center(self.view, [])
        self.assertEqual(panel.next_tick, 101)
        self.fetch.reset_mock()
        self.clock.return_value += 1
        panel.refresh()
        self.fetch.assert_called_once_with(['status'])
        self.clock.return_value += 3
        panel.refresh()
        self.calendar.assert_called_once()
        self.queue.assert_called_with(self.view)
        self.assertEqual(self.queue.call_count, 2)
        self.state.update(window_count=0, job_count=0)
        self.fetch.reset_mock()
        with patch.object(center, 'jobs_summary', None):
            panel.key(self.view, '\x12')
        topics = [c.args[0][0] for c in self.fetch.call_args_list]
        self.assertNotIn('jobs', topics)
        self.assertNotIn('windows', topics)
        self.assertIn('No jobs running', self.render(panel))
        panel.key(self.view, 'c')
        self.fetch.reset_mock()
        self.calendar.reset_mock()
        self.queue.reset_mock()
        self.assertIsNone(panel.next_tick)
        for _ in range(6):
            panel.key(self.view, ' ')
            panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, ' ')
        self.assertIn('Keep one', panel.note)
        panel.key(self.view, '\x1b')
        self.assertEqual(panel.sections, ['activity'])
        self.fetch.assert_called_once_with(['status'])
        self.calendar.assert_not_called()
        self.queue.assert_not_called()

    def test_customization_identity_conflicts_and_invalid_preferences(self):
        panel = center.Center(self.view, ['customize'])
        stale = center.Center(self.view, ['customize'])
        self.fetch.assert_not_called()
        panel.key(self.view, '-')
        self.assertEqual(panel.selected, 'status')
        panel.key(self.view, ' ')
        panel.key(self.view, 'm')
        self.assertIn('[ ] System', self.render(panel, 12, 24))
        stale.key(self.view, ' ')
        self.assertIn('elsewhere', stale.note)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(set(json.loads(self.path.read_text())), {'order', 'hidden', 'compact'})
        panel = center.Center(self.view, [])
        self.assertTrue(panel.compact)
        self.assertEqual(panel.selected, 'windows')
        self.assertNotIn('status', panel.sections)
        panel.key(self.view, 'c')
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, ' ')
        panel.key(self.view, '\x1b')
        self.assertEqual(panel.sections[1], 'status')
        self.path.write_text('{"order":[]}')
        panel = center.Center(self.view, ['customize'])
        panel.key(self.view, '+')
        panel.key(self.view, ' ')
        self.assertIn('Cannot save', panel.note)
        self.assertEqual(self.path.read_text(), '{"order":[]}')
        self.path.unlink()
        self.path.symlink_to(self.path.parent/'missing')
        panel.key(self.view, ' ')
        self.assertTrue(self.path.is_symlink())

    def test_hidden_panes_and_menus_suspend_collection(self):
        panel = center.Center(self.view, [])
        self.fetch.reset_mock()
        self.view.workspace = SimpleNamespace(visible=lambda pane: False)
        panel.refresh()
        self.assertFalse(panel.cards or panel.cells)
        self.view.workspace = None
        self.view.browser = lists.Browser(panel.collection())
        panel.refresh()
        self.fetch.assert_not_called()
        self.view.browser = None
        self.assertNotIn('Studio', self.render(panel))
        panel.refresh()
        self.assertIn('Studio', self.render(panel))
        self.assertIn('Enlarge', self.render(panel, 7, 24))

    def test_partial_failure_and_compact_refresh(self):
        self.sources['agents'] = dict(unavailable=True)
        self.queue.side_effect = ValueError('personal information')
        panel = center.Center(self.view, [])
        screen = self.render(panel)
        self.assertIn('Build queue unavailable', screen)
        self.assertIn('Print booklet', screen)
        self.assertIn('Ctrl+R to retry', screen)
        self.assertNotIn('personal information', screen)
        panel.key(self.view, 'm')
        for w in (78, 80, 120):
            screen = self.render(panel, 14, w)
            self.assertIn('Activity', screen)
            self.assertIn('Battery', screen)
        for w in range(24, 88):
            self.assertIn('Esc', self.render(panel, 14, w))

    def test_local_calendar_and_control_characters(self):
        folder = Path.home()/'GNUstep/Library/LumenCalendar/Stores'
        folder.mkdir(parents=True)
        day = datetime.now() + timedelta(days=1)
        (folder/'Studio.ics').write_text(
            f'BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART:{day:%Y%m%d}T123000\n'
            'SUMMARY:Visit the studio\nEND:VEVENT\nEND:VCALENDAR\n')
        self.sources['windows']['windows'][1]['title'] = '東京\x1b[2J\n' + '路'*80
        with patch.object(center.start, 'upcoming', self.upcoming):
            panel = center.Center(self.view, [])
        screen = self.render(panel)
        self.assertIn('Visit the studio', screen)
        self.assertIn('Tomorrow', screen)
        self.assertIn('東京', screen)
        self.assertNotIn('\x1b', screen)

    def test_filter_and_mouse_use_section_not_snapshot_destinations(self):
        panel = center.Center(self.view, [])
        self.render(panel)
        def click(section, event):
            x, y = next((x, y) for y, hits in panel.cells.items() for x, _, s in hits if s == section)
            with patch.object(curses, 'getmouse', return_value=(0, x, y, 0, event)):
                return panel.key(self.view, curses.KEY_MOUSE)
        self.assertIsNone(click('agents', curses.BUTTON1_CLICKED))
        self.assertEqual(panel.selected, 'agents')
        self.assertEqual(click('jobs', curses.BUTTON3_CLICKED), 'actions')
        self.assertEqual(panel.selected, 'jobs')
        self.assertEqual(click('activity', curses.BUTTON1_DOUBLE_CLICKED), ('run', lists.Command(('activity',))))
        panel.refresh()
        self.assertEqual(panel.selected, 'activity')
        self.assertFalse(panel.cells)
        browser = lists.Browser(panel.collection())
        browser.filter('calendar')
        browser.spec.focus(panel, browser.positions[browser.selected])
        self.assertEqual(panel.key(self.view, browser.key('\n')), ('draft', '/open Calendar'))
        panel.key(self.view, 'm')
        for w in (24, 78, 120):
            self.render(panel, 12, w)
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')
        with self.assertRaises(ValueError):
            center.Center(self.view, ['bogus'])


if __name__ == '__main__':
    unittest.main()
