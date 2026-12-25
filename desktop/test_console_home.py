# SPDX-License-Identifier: GPL-2.0-or-later
"""Home uses disposable stores, synthetic shell replies and no SSH process."""
import curses
from datetime import datetime
import os
import plistlib
import shlex
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_automation as automation
from console_art import Palette
import console_home as home
import console_remote
import console_tabs
from console_rich import width
from console_sessions import Sessions
import console_workflows as workflows


class HomeTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.root = Path(root)
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_CONFIG_HOME=root,
                                     XDG_RUNTIME_DIR=root, XDG_STATE_HOME=root, NO_COLOR='1',
                                     LUMEN_MCP_SESSION_TOKEN=''))
        self.state = dict(sharing=False, personal_login=False, job_count=1, new=3, attention=1)
        self.library = dict(total=2, counts={'Needs answer': 1, 'Completed': 1}, threads=[
            dict(id='t-0123abcd', title='Private notes', running=False, state='Completed'),
            dict(id='t-abcdef00', title='東京', running=True, state='Needs answer')])
        self.activity = dict(jobs=[dict(id='abcd12-42', label='Print invoice', app='Editor',
                                       can_show=True, percent=70)])
        self.tasks = self.library
        self.fetch = self.enterContext(patch('console_cli.execute', side_effect=lambda argv: {
            ('status',): self.state, ('chats',): self.library, ('agents',): self.tasks,
            ('jobs',): self.activity}[tuple(argv)]))
        self.enterContext(patch('console_cli.rpc', return_value=self.state))
        self.ssh = self.enterContext(patch('console_remote.subprocess.Popen', side_effect=AssertionError))
        self.sample = self.enterContext(patch('console_home.Samples.system', autospec=True, side_effect=AssertionError))
        self.view = SimpleNamespace(sessions=Sessions(), project_root=None, picks={},
                                    palette=Palette('mono'), screen=Mock())
        self.path = self.root/'lumenstep'/'console'/'home.json'

    def select(self, panel, draft):
        panel.key(self.view, curses.KEY_HOME)
        for row in panel.rows:
            if row.draft == draft:
                self.assertEqual(panel.rows[panel.index], row)
                return
            panel.key(self.view, curses.KEY_DOWN)
        self.fail(draft)

    def test_cached_summary_never_polls_or_keeps_names(self):
        console_remote.change(['add', 'Mars', 'user@private.invalid'])['apply']()
        home.cache_summary(self.view, self.state)
        self.fetch.assert_called_once_with(['chats'])
        self.fetch.reset_mock()
        for w in (66, 80, 120):
            self.view.picks = {}
            def put(y, x, text, style):
                self.assertLess(x+width(text), w)
                self.assertIn(y, range(10, 14))
            self.assertTrue(home.draw_summary(self.view, put, 10, 4, w))
            commands = [cmd for row in self.view.picks.values() for _, cmd in row]
            self.assertIn('/home', commands)
            self.assertIn('/notifications open', commands)
        self.assertFalse(home.draw_summary(self.view, put, 10, 3, 80))
        self.assertNotIn('Private', str(self.view.home_summary))
        self.assertNotIn('Mars', str(self.view.home_summary))
        self.assertIn('1 waiting', str(self.view.home_summary))
        self.fetch.assert_not_called()
        self.assertFalse(self.path.exists())

    def test_metrics_require_personal_login_and_reset_after_sharing(self):
        def sample(samples, battery):
            for key, value in zip(('CPU', 'Memory', 'Disk', 'Battery'),
                                  (17 if samples.series['CPU'] else None, 48, 32, battery)):
                samples.series[key].append(value)
        self.sample.side_effect = sample
        self.state.update(personal_login=True, battery=82)
        panel = home.Home(self.view, [])
        self.assertIn('RAM 48% · Disk 32%', str(self.view.home_summary))
        self.assertIn('CPU —', panel.rows[0].label)
        panel.refresh()
        self.assertIn('CPU 17%', panel.rows[0].label)
        self.assertIn('Battery 82%', panel.rows[0].label)
        self.state['sharing'] = True
        panel.refresh()
        self.assertEqual(self.sample.call_count, 2)
        self.state['sharing'] = False
        panel.refresh()
        self.assertIn('CPU —', panel.rows[0].label)

    def test_prompt_integration_opens_notification_history(self):
        from console_tui import Console
        self.state.update(lines=['Desk'], dnd=False, personal=False)
        screen = Mock()
        screen.getmaxyx.return_value = (28, 120)
        with patch('console_tui.execute', return_value=self.state) as run:
            view = Console(screen)
            view.draw()
            self.assertIn('/home', [c.args[2] for c in screen.addstr.call_args_list])
            self.assertIsNone(view.deadline())
            view.set_line('/home')
            view.submit()
            view.draw()
            self.assertIsNotNone(view.deadline())
            view.key('c')
            self.assertIsNone(view.deadline())
            view.key('\x1b')
            view.key(curses.KEY_DOWN)
            view.key('\n')
            self.assertEqual(view.line, '')
            self.assertIsNone(view.panel)
            self.assertIsNone(view.deadline())
            run.assert_any_call(['notifications', 'open'], interactive=True)

    def test_sharing_lock_and_missing_status_erase_rows(self):
        panel = home.Home(self.view, [])
        self.select(panel, '/chat t-0123abcd')
        self.state['sharing'] = True
        with patch('console_home._schedules', side_effect=AssertionError):
            self.assertIsNone(panel.key(self.view, '\n'))
            for self.state in ({}, {'sharing': False, 'locked': True}, {'redacted': True}):
                panel.refresh()
                self.assertNotIn('Private', str(panel.rows))
                self.assertNotIn('notifications', str(self.view.home_summary))
                self.assertFalse(panel.cells)
        self.state = dict(sharing=False)
        self.library['redacted'] = True
        panel.refresh()
        self.assertTrue(panel.hidden)
        self.fetch.side_effect = OSError('secret')
        panel.refresh()
        self.assertNotIn('secret', str(panel.rows))

    def test_stable_target_and_drafts(self):
        panel = home.Home(self.view, [])
        self.assertIsNotNone(panel.next_tick)
        self.select(panel, '/chat t-abcdef00')
        self.library['threads'].insert(0, dict(id='t-aaaaaaaa', title='Other',
                                               running=True, state='Permission'))
        panel.refresh()
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/chat t-abcdef00'))
        self.library['threads'].pop()
        panel.refresh()
        self.assertEqual(panel.index, -1)
        self.assertIsNone(panel.key(self.view, '\n'))
        for target in ('/notifications open', '/quiet 30m', '/session'):
            self.select(panel, target)
            self.assertEqual(panel.key(self.view, '\n'), ('draft', target))
        self.state['dnd'] = True
        panel.refresh()
        self.select(panel, '/quiet off')
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')
        panel.close()
        self.assertIsNone(panel.next_tick)
        self.assertFalse(panel.rows)

    def test_schedules_session_pins_and_favorites(self):
        for name, when in [('Later', '08:00'), ('Desk time', '11:00'), ('Event', 'jobs')]:
            workflows.save(name, [['theme', 'dark']])
            automation.schedule(['on' if when == 'jobs' else 'daily', when, name])['apply']()
        self.enterContext(patch('console_home.datetime')).now.return_value = datetime(2026, 1, 1, 10)
        for name in ('Mars', 'Venus'):
            console_remote.change(['add', name, 'user@private.invalid'])['apply']()
        self.view.sessions.handle(['session', 'Studio'])
        self.view.sessions.handle(['pin', '/status'])
        panel = home.Home(self.view, [])
        self.assertIn('Today 11:00', str(self.view.home_summary))
        self.assertIn('Tomorrow 08:00', str(panel.rows))
        self.assertIn('When a live activity', str(panel.rows))
        self.assertIn(home.Row('pin', '/status', '/status', 'Pinned'), panel.rows)
        self.select(panel, "/schedule show 'Desk time'")
        self.assertEqual(panel.key(self.view, '\n'), ('draft', "/schedule show 'Desk time'"))
        self.select(panel, '/remote connect Venus')
        panel.key(self.view, 'f')
        self.assertEqual(panel.key(self.view, '\n'), ('draft', '/remote connect Venus'))
        panel = home.Home(self.view, [])
        self.assertEqual([r.machine for r in panel.rows if r.machine], ['Venus', 'Mars'])
        self.assertNotIn('private.invalid', str(panel.rows) + self.path.read_text())
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.ssh.assert_not_called()

    def test_customize_and_concurrent_edit(self):
        panel = home.Home(self.view, ['customize'])
        other = home.Home(self.view, ['customize'])
        self.assertIsNone(panel.next_tick)
        panel.key(self.view, '-')
        panel.key(self.view, ' ')
        other.key(self.view, ' ')
        self.assertIn('changed elsewhere', other.note)
        self.assertIsNone(panel.key(self.view, '\x1b'))
        self.assertNotIn('status', [r.section for r in panel.rows])
        self.assertEqual(panel.rows[0].section, 'notifications')
        self.assertNotIn('/status', dict(self.view.home_summary))
        self.path.unlink()
        self.path.symlink_to(self.root/'missing')
        panel = home.Home(self.view, ['customize'])
        panel.key(self.view, ' ')
        self.assertIn('Cannot save', panel.note)
        self.assertTrue(self.path.is_symlink())

    def test_projects_are_in_memory_and_layouts_use_private_storage(self):
        workspace = SimpleNamespace()
        self.view.workspace = workspace
        other = SimpleNamespace(workspace=workspace)
        projects = [self.root/f"Field's study {i}" for i in range(6)]
        for root in projects + [self.root/'.ssh']:
            root.mkdir()
            other.project_root = root
            home.remember_project(other)
        self.view.project_root = projects[3]
        home.remember_project(self.view)
        console_tabs.saved('save', 'Blue sky', [['prompt'], ['status', 'jobs']])
        console_tabs.saved('save', 'Broken', [['prompt']])
        (self.root/'lumenstep/console-tabs/Broken.json').chmod(0o644)
        panel = home.Home(self.view, [])
        recent = [r for r in panel.rows if r.section == 'project']
        self.assertEqual([r.label for r in recent], [projects[n].name for n in (3, 5, 4, 2, 1)])
        self.assertEqual(recent[0].detail, 'Current')
        self.assertEqual(shlex.split(recent[0].draft), ['/project', str(self.view.project_root)])
        summary = dict(self.view.home_summary)
        self.assertEqual(summary['/tabs list'], '1 layout')
        self.assertEqual(summary['/project'], '5 projects')
        self.assertNotIn('Blue sky', str(summary))
        self.assertNotIn("Field", str(summary))
        self.assertNotIn('Broken', str(panel.rows))
        self.assertFalse(self.path.exists())
        self.assertFalse(home.start.projects(SimpleNamespace()))
        self.select(panel, recent[0].draft)
        self.assertFalse(panel.primary(recent[0].draft))
        projects[3].rename(self.root/'old')
        projects[3].mkdir()
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertEqual(panel.index, -1)
        command = "/tabs open 'Blue sky'"
        self.select(panel, command)
        self.assertEqual(panel.key(self.view, '\n'), ('draft', command))
        self.assertFalse(panel.primary(command))
        ident = console_tabs.saved('identity', 'Blue sky')
        console_tabs.saved('remove', 'Blue sky', ident)
        console_tabs.saved('save', 'Blue sky', [['audio']])
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertEqual(panel.index, -1)

    def test_local_calendar_visibility_dates_bounds_and_selection(self):
        self.enterContext(patch('console_start.datetime')).now.return_value = datetime(2026, 1, 1, 10)
        stores = self.root/'GNUstep/Library/LumenCalendar/Stores'
        stores.mkdir(parents=True)
        defaults = self.root/'GNUstep/Defaults'
        defaults.mkdir()
        (defaults/'LumenCalendar.plist').write_bytes(plistlib.dumps({'LumenCalendarHidden': ['local:Hidden']}))

        def event(name, start):
            return f'BEGIN:VEVENT\nSUMMARY:{name}\nDTSTART:{start}\nLOCATION:Private place\nEND:VEVENT\n'

        file = stores/'Studio.ics'
        file.write_text(event('Yesterday', '20251231T160000') + event('Breakfast', '20260101T090000')
                        + event('Too late', '20260108T093000') + event('Next week', '20260106T160000')
                        + event('Trip', '20260102') + event('Lunch\\nPlans', '20260101T120000')
                        + event('Later', '20260106T170000'))
        (stores/'Hidden.ics').write_text(event('Hidden', '20260101T110000'))
        (stores/'Link.ics').symlink_to(stores/'Hidden.ics')
        (stores/'Large.ics').write_text(event('Large', '20260101T110000') + ' ' * (513 * 1024))
        panel = home.Home(self.view, [])
        self.assertEqual([(r.label, r.detail) for r in panel.rows if r.section == 'calendar'],
                         [('Lunch Plans', 'Today 12:00'), ('Trip', 'Tomorrow · All day'), ('Next week', 'Tue 16:00')])
        self.assertNotIn('Private place', str(panel.rows))
        self.assertNotIn('Lunch', str(self.view.home_summary))
        self.assertEqual(dict(self.view.home_summary)['/open Calendar'], '3+ events')
        self.assertNotIn('12:00', str(self.view.home_summary))
        self.select(panel, '/open Calendar')
        file.write_text(event('Replacement', '20260101T120000'))
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertEqual(panel.index, -1)
        file.unlink()
        panel.refresh()
        self.assertNotIn('calendar', [r.section for r in panel.rows])
        self.assertFalse(self.path.exists())

    def test_large_assistant_library_uses_task_priority(self):
        self.library = dict(total=41, threads=[], counts={'Needs answer': 1})
        panel = home.Home(self.view, [])
        self.assertIn('/chat t-abcdef00', [row.draft for row in panel.rows])
        self.assertIn('1 waiting', str(self.view.home_summary))
        self.fetch.assert_any_call(['agents'])
        self.tasks['redacted'] = True
        panel.refresh()
        self.assertTrue(panel.hidden)

    def test_blocked_desktop_does_not_consult_sources(self):
        with patch('console_start.upcoming', side_effect=AssertionError), \
                patch('console_tabs.names', side_effect=AssertionError):
            for flag in ('sharing', 'locked', 'redacted', 'offline', 'unavailable', 'error'):
                home.cache_summary(self.view, {**self.state, flag: True})
                self.assertEqual(list(dict(self.view.home_summary)), ['/doctor'])
            with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='sample'):
                home.cache_summary(self.view, self.state)
                self.assertNotIn('/agents', dict(self.view.home_summary))
        self.fetch.assert_not_called()

    def test_live_tasks_recheck_identity_permissions_and_privacy(self):
        panel = home.Home(self.view, [])
        self.assertIn('Print invoice', str(panel.rows))
        self.assertNotIn('Print invoice', str(self.view.home_summary))
        self.select(panel, '/jobs show abcd12-42')
        self.activity['jobs'][0]['percent'] = 90
        panel.refresh()
        self.assertEqual(panel.rows[panel.index].detail, '90%')
        self.activity['jobs'][0]['can_show'] = False
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertEqual(panel.index, -1)
        self.activity['jobs'].insert(0, dict(id='bad id', label='Unsafe', can_show=True))
        panel.refresh()
        self.assertNotIn('Unsafe', str(panel.rows))
        self.select(panel, '/jobs')
        self.activity['jobs'] = []
        self.assertIsNone(panel.key(self.view, '\n'))
        self.activity['redacted'] = True
        panel.refresh()
        self.assertTrue(panel.hidden)
        self.assertNotIn('Private', str(panel.rows))
        self.fetch.side_effect = [self.state, self.library, {}, dict(sharing=True)]
        panel.refresh()
        self.assertTrue(panel.hidden)
        self.assertNotIn('Private', str(panel.rows))
        self.assertNotIn('/agents', dict(self.view.home_summary))

    def test_issues_use_one_sample_and_respect_custom_order(self):
        def sample(samples, battery):
            for key, value in zip(('CPU', 'Memory', 'Disk', 'Battery'), (None, 90, 98, battery)):
                samples.series[key].append(value)

        self.sample.side_effect = sample
        self.state.update(personal_login=True, battery=14)
        panel = home.Home(self.view, [])
        self.sample.assert_called_once()
        self.assertEqual(dict(self.view.home_summary)['/health'], '3 issues')
        self.assertEqual([r.draft for r in panel.rows if r.section == 'issues'],
                         ['/doctor storage', '/status', '/power'])
        panel.key(self.view, 'c')
        panel._save(['issues'], [])
        self.state['personal_login'] = False
        with patch('console_start.upcoming', side_effect=AssertionError), \
                patch('console_tabs.names', side_effect=AssertionError):
            self.fetch.reset_mock()
            panel.key(self.view, '\x1b')
            self.assertEqual(panel.rows[0].draft, '/home customize')
            self.assertTrue(all(c.args == (['status'],) for c in self.fetch.call_args_list))
            self.sample.assert_called_once()
            self.state['personal_login'] = True
            panel.refresh()
            self.assertEqual(list(dict(self.view.home_summary)), ['/health'])
            self.assertEqual(panel.index, -1)

    def test_personalized_summary_fits_and_reserves_home_without_polling(self):
        self.view.home_summary = [('/' + key, 'Shortcuts') for key in home._SECTIONS]
        self.view.home_summary[1] = ('/notifications open', '2 alerts · 3 new')
        for available in range(4, 15):
            for w in (34, 52, 65, 66, 88, 124):
                self.view.picks = {}
                def put(y, x, text, style):
                    self.assertIn(y, range(5, 5 + available))
                    self.assertLess(x + width(text), w)
                self.assertTrue(home.draw_summary(self.view, put, 5, available, w))
                picks = [cmd for row in self.view.picks.values() for _, cmd in row]
                self.assertEqual(picks[-1], '/home')
                self.assertIn('/notifications open', picks)
        self.fetch.assert_not_called()

    def test_mono_resize_click_and_no_io_in_draw(self):
        panel = home.Home(self.view, [])
        self.fetch.reset_mock()
        for h, w in ((12, 24), (16, 42), (20, 62), (30, 120)):
            parts = []
            def put(y, x, text, style):
                self.assertLess(x+width(text), w, text)
                self.assertIn(y, range(h))
                parts.append(text)
            panel.draw(self.view, put, h, w)
            self.assertIn('›', parts)
            y = list(panel.cells)[1]
            with patch('curses.getmouse', return_value=(0, 4, y, 0, curses.BUTTON1_CLICKED)):
                panel.key(self.view, curses.KEY_MOUSE)
            self.assertEqual(panel.selected, panel.cells[y])
            with patch('curses.getmouse', return_value=(0, 4, y, 0, curses.BUTTON3_CLICKED)):
                self.assertEqual(panel.key(self.view, curses.KEY_MOUSE), 'actions')
        self.fetch.assert_not_called()

    def test_friday_after_work_shows_monday_and_power_guard(self):
        with patch.object(automation, '_check_seat'):
            automation.review('Morning', '09:00', True, True, [['quiet', '30m']], enable=True)['apply']()
            automation.review('Weekend', '08:00', False, False, [['theme', 'light']], enable=True)['apply']()
        with patch.object(home, 'datetime') as clock:
            clock.now.return_value = datetime(2026, 12, 25, 17)
            self.assertEqual(home._schedules(), [(1, '08:00', 'Weekend', 'Tomorrow 08:00'),
                                                 (3, '09:00', 'Morning', 'Monday 09:00 · AC only')])


if __name__ == '__main__':
    unittest.main()
