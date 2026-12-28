# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the live views with disposable shell snapshots and synthetic counters."""
import curses
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace as NS
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Palette
from console_dashboard import Dashboard
from console_monitor import METRICS, process_rows, trace
from console_tui import actions, wrap, clip, width


class Dashboards(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, NO_COLOR='1', XDG_CONFIG_HOME=str(self.root)))
        self.status = dict(personal_login=False, lines=['Studio · 2 windows', 'Activities  1'])
        self.state = dict(status=self.status)
        self.fetch = Mock(side_effect=lambda argv: self.state[argv[0]])

    def open(self, topic):
        dashboard = Dashboard(topic, self.fetch)
        dashboard.refresh()
        return dashboard

    def draw(self, dashboard, w=80, h=24):
        view = NS(palette=Palette(), screen=Mock())
        rows = [[' '] * w for _ in range(h)]

        def put(y, x, text, style):
            self.assertTrue(0 <= y < h and 0 <= x < w-1, (x, y))
            for ch in clip(text, w-x-1):
                rows[y][x] = ch
                x += width(ch)

        with patch.object(dashboard, 'fetch', side_effect=AssertionError('RPC in redraw')):
            dashboard.draw(view, put, h, w, wrap, clip, width)
        view.screen.refresh.assert_called_once()
        return '\n'.join(''.join(row).rstrip() for row in rows)

    def test_preview_and_sharing_never_sample_hardware(self):
        self.state['network'] = dict(device='wifi0', deviceType='wifi', lines=['Lab'])
        with patch('console_dashboard.Path.read_text', side_effect=AssertionError), \
                patch('console_dashboard.shutil.disk_usage', side_effect=AssertionError):
            dash = self.open('status')
            dash.refresh()
            self.assertIn('Sample', self.draw(dash, 24, 12))
            self.assertIn('Battery', self.draw(dash))
            self.assertIn('Unavailable', self.draw(self.open('network')))
            self.status.update(sharing=True, personal_login=True)
            dash.refresh()
            self.assertNotIn('Studio', self.draw(dash))
            self.assertFalse(dash.samples.series['CPU'])
            self.assertNotIn('Lab', self.draw(self.open('network')))

    def test_cpu_disk_memory_and_missing_samples(self):
        self.status.update(personal_login=True, battery=82)
        usage = NS(used=23, total=100, free=74)
        memory = 'MemTotal: 200 kB\nMemAvailable: 80 kB'
        with patch('console_dashboard.Path.read_text', side_effect=[
                'cpu  5 0 1 9 0 0 0 0 1', memory, 'cpu  8 0 1 16 0 0 0 0 3', memory,
                OSError(), 'MemTotal: 0']), patch('console_dashboard.shutil.disk_usage',
                                                   side_effect=[usage, usage, OSError()]):
            dash = self.open('status')
            self.assertIsNone(dash.samples.series['CPU'][-1])
            dash.refresh()
            text = self.draw(dash)
            for value in ('30%', '60%', '23%', '82%'):
                self.assertIn(value, text)
            dash.refresh()
            for name in ('CPU', 'Memory', 'Disk'):
                self.assertIsNone(dash.samples.series[name][-1])

    def test_interface_rates_reset_and_wireless_signal(self):
        self.status.update(personal_login=True)
        self.state['network'] = dict(device='wifi0', deviceType='wifi', lines=['Lab', 'Gateway  192.0.2.1'])
        link = 'wifi0: 0000 70. -55. -256.'
        with patch('console_dashboard.Path.read_text', side_effect=[
                'wifi0: 0 1 2 3 4 5 6 7 0', link, 'wifi0: 4096 1 2 3 4 5 6 7 200', link,
                'wifi0: 3 1 2 3 4 5 6 7 0', link, 'eth0: 1 1 2 3 4 5 6 7 1']), \
                patch('console_dashboard.time.monotonic', side_effect=[2, 4, 5, 6]):
            dash = self.open('network')
            dash.refresh()
            text = self.draw(dash)
            for value in ('Lab', '-55 dBm', '2.0 KiB/s', '100 B/s', 'Gateway'):
                self.assertIn(value, text)
            self.assertEqual(dash.key('\n'), '/network open')
            dash.refresh()
            self.assertIsNone(dash.samples.series['↓ Down'][-1])
            self.state['network'].update(device='eth0', deviceType='ethernet')
            dash.refresh()
            self.assertEqual(list(dash.samples.series['↑ Up']), [None])
            self.assertNotIn('dBm', self.draw(dash))

    def test_default_device_controls_and_selection_guard(self):
        speaker = dict(target='@sink-abc', mute=False, available=True, label='Speakers', selected=True,
                       volume=95, max_volume=100)
        second = dict(speaker, target='@sink-usb', selected=False, label='Headset')
        mic = dict(speaker, target='@source-mic', label='Microphone', volume=149, mute=True, max_volume=150)
        self.state['audio'] = dict(outputs=[speaker, second], inputs=[mic], device_list='audio')
        dash = self.open('audio')
        self.assertIn('Microphone', self.draw(dash))
        dash.key(curses.KEY_RIGHT)
        self.fetch.assert_any_call(['audio', 'volume', '100', '@sink-abc'])
        dash.key('m')
        self.fetch.assert_any_call(['audio', 'mute', '@sink-abc'])
        dash.key(curses.KEY_DOWN)
        self.fetch.reset_mock()
        self.assertEqual(dash.key('\n'), '/audio use @sink-usb')
        dash.key('m')
        dash.key(curses.KEY_LEFT)
        self.fetch.assert_not_called()
        dash.key(curses.KEY_DOWN)
        dash.key(curses.KEY_RIGHT)
        self.fetch.assert_any_call(['audio', 'input', 'volume', '150', '@source-mic'])
        dash.key('m')
        self.fetch.assert_any_call(['audio', 'input', 'unmute', '@source-mic'])
        self.state['audio']['inputs'] = []
        dash.refresh()
        self.fetch.reset_mock()
        dash.key('m')
        self.fetch.assert_not_called()
        self.assertIn('Target gone', self.draw(dash))

    def power(self, **changes):
        self.state['power'] = dict(
            available=True, hasBattery=True, source='On battery', summary='82%', capacity=82, acOnline=False,
            powerWatts=11.8, healthPercent=92, cycleCount=214, chargeLimit=80, profile='balanced',
            profiles=['power-saver', 'balanced', 'performance'], profileEditable=True, saverActive=False,
            brightness=60, editable=True, kbdBrightness=3, kbdEditable=True, stayAwakeMode='off',
            stayAwakeDuration='indefinite', stayAwakeRemaining=None, autoAwakeReasons=['Claude Code'],
            effectiveKeepAwake=True, activeRuleSource='battery', displayOffSeconds=300, lockDelaySeconds=60,
            sleepDelaySeconds=900, lines=['82%']) | changes
        return self.open('power')

    def choose(self, dash, ident):
        dash.index = next(i for i, row in enumerate(dash.items) if row['id'] == ident)

    def test_power_readings_and_rows_fit_every_width(self):
        dash = self.power()
        text = self.draw(dash)
        for part in ('82%', '11.8 W', '92% health', '214 cycles', '80% limit', 'On Battery', 'Suspend 15 min',
                     'Display brightness', '60%', 'Keyboard backlight', 'Auto: Claude Code', 'Balanced',
                     'Battery Saver', 'Open Power Settings', 'Keep Awake 1 hr'):
            self.assertIn(part, text)
        for w, h in ((24, 12), (31, 12), (44, 16), (54, 20), (120, 40)):
            for i in range(len(dash.items)):
                dash.index = i
                self.assertIn(dash.items[i]['label'][:8], self.draw(dash, w, h), (w, i))
        dash.index = 0
        for _ in range(9):
            dash.key(curses.KEY_UP)
            self.draw(dash, 24, 12)
        self.assertIn('92% health', self.draw(dash, 24, 12))
        dash.key(curses.KEY_DOWN)
        self.assertIn('Keyboard', self.draw(dash, 24, 12))
        dash = self.power(hasBattery=False, capacity=None, powerWatts=None, healthPercent=None, cycleCount=None,
                          chargeLimit=None, kbdBrightness=None, activeRuleSource='ac')
        text = self.draw(dash)
        self.assertIn('AC Power · Desktop', text)
        self.assertIn('Plugged In', text)
        for part in ('Battery', 'Keyboard'):
            self.assertNotIn(part, text)
        self.fetch.reset_mock()
        dash.key('s')
        self.fetch.assert_not_called()

    def test_power_keys_adjust_toggle_and_fill(self):
        dash = self.power()
        with patch('console_dashboard.time.monotonic', return_value=5) as now:
            # The second press builds on the requested level, not the stale reading.
            dash.key(curses.KEY_RIGHT)
            dash.key(curses.KEY_RIGHT)
            self.assertEqual([c.args[0] for c in self.fetch.call_args_list if len(c.args[0]) > 1],
                             [['power', 'brightness', '65'], ['power', 'brightness', '70']])
            self.assertEqual(dash.key('\n'), '/power brightness 70')
            now.return_value = 7
            dash.refresh()
            self.assertEqual(dash.items[0]['level'], 60)
        self.choose(dash, 'keyboard')
        dash.key(curses.KEY_LEFT)
        self.fetch.assert_any_call(['power', 'kbd-brightness', '0'])
        for ident, command in (('awake', '/power awake 1h'), ('unlocked', '/power keep-unlocked 1h'),
                               ('profile', '/power profile performance'), ('saver', '/power saver on'),
                               ('open', '/power open')):
            self.choose(dash, ident)
            self.fetch.reset_mock()
            self.assertEqual(dash.key('\n'), command)
            self.assertIsNone(dash.key(curses.KEY_RIGHT))
            self.fetch.assert_not_called()
        dash.key('a')
        self.fetch.assert_any_call(['power', 'awake', '1h'])
        dash.key('s')
        self.fetch.assert_any_call(['power', 'saver', 'on'])
        dash = self.power(stayAwakeMode='unlocked', stayAwakeDuration='1h', stayAwakeRemaining=61, saverActive=True,
                          editable=False, profileEditable=False)
        self.assertIn('Keep Unlocked · 2 min left', self.draw(dash))
        self.assertIsNone(dash.key('\n'))
        self.choose(dash, 'profile')
        self.assertIsNone(dash.key('\n'))
        self.choose(dash, 'unlocked')
        self.assertEqual(dash.key('\n'), '/power keep-unlocked off')
        dash.key('a')
        self.fetch.assert_any_call(['power', 'awake', 'off'])
        dash.key('s')
        self.fetch.assert_any_call(['power', 'saver', 'off'])

    def test_power_hides_while_sharing_and_in_preview(self):
        dash = self.power()
        self.status.update(sharing=True)
        dash.refresh()
        self.fetch.reset_mock()
        for key in ('a', 's', '\n', curses.KEY_RIGHT):
            self.assertIsNone(dash.key(key))
        self.fetch.assert_not_called()
        self.assertNotIn('Claude Code', self.draw(dash))
        self.status.update(sharing=False)
        self.state['power'] = dict(available=False, lines=['Power information requires a personal login.'])
        dash = self.open('power')
        self.assertIn('requires a personal login', self.draw(dash))
        self.assertIsNone(dash.key('a'))
        self.assertIsNone(dash.key('\n'))

    def test_demo_titles_are_independent_of_dashboards_and_exclude_private_windows(self):
        win = dict(id=7, app='Notes', app_id='LumenNotes', title='Agenda',
                   workspace=1, placement='left', focused=True)
        self.state['windows'] = dict(lines=['Raw titles'], windows=[
            win, dict(win, id=8, title='Incognito'), dict(win, id=9, app_id='KeePassXC'),
            dict(win, id=10, app_id='LumenAssistant'), dict(win, id=11, protected=True)])
        self.state['workspace'] = dict(workspaces=[dict(number=1, name='Studio', active=True, windows=5)])
        for choices in ([], ['titles'], ['dashboards'], ['dashboards', 'titles']):
            self.status.update(sharing=True, presentation=choices)
            dashboard = self.open('status')
            self.assertEqual(bool(dashboard.data.get('redacted')), 'dashboards' not in choices)
            windows = self.open('windows')
            text = self.draw(windows)
            self.assertEqual('Agenda' in text, 'titles' in choices)
            self.assertEqual('Studio' in text, len(choices) == 2)
            self.assertEqual(windows.items, [win] if 'titles' in choices else [])
            self.assertNotIn('Raw titles', str(windows.data))
        self.status.update(locked=True)
        self.assertFalse(self.open('windows').items)

    def test_windows_stay_selected_by_id_and_disappear_on_sharing(self):
        win = dict(id=7, app='Notes', title='Private', workspace=1, placement='left', focused=True)
        self.state['windows'] = dict(windows=[win, dict(win, id=9, focused=False)])
        self.state['workspace'] = dict(workspaces=[dict(number=1, name='Studio', active=True, windows=2)])
        dash = self.open('windows')
        self.assertIn('Studio', self.draw(dash, 24, 12))
        event = (0, 4, max(dash.cells), 0, curses.BUTTON1_CLICKED)
        with patch('console_dashboard.curses.getmouse', return_value=event):
            dash.key(curses.KEY_MOUSE)
        self.state['windows']['windows'].reverse()
        dash.refresh()
        self.assertEqual(dash.key('\n'), '/windows focus @9')
        self.assertIn('/windows move @9', dict(actions(dash.data)))
        self.status.update(sharing=True)
        dash.refresh()
        self.assertNotIn('Private', self.draw(dash))
        self.assertIsNone(dash.key('\n'))
        self.assertFalse(list(actions(dash.data)))

    def test_jobs_progress_and_compact_scroll(self):
        jobs = [dict(id=f'job-{i}', app='Files', label='Copy', status='Moving', stopping=False,
                     percent=i * 10, can_show=True, can_cancel=True) for i in range(10)]
        self.state['jobs'] = dict(jobs=jobs)
        dash = self.open('jobs')
        self.draw(dash, 24, 12)
        for _ in range(3):
            dash.key(curses.KEY_NPAGE)
        self.assertIn('90%', self.draw(dash, 24, 12))
        self.assertEqual(dash.key('\n'), '/jobs show job-9')
        jobs[-1].update(stopping=True, percent=None, can_show=False)
        dash.refresh()
        self.assertIn('Canceling', self.draw(dash))
        self.assertIsNone(dash.key('\n'))
        self.state['jobs'] = dict(redacted=True, lines=['Hidden'], jobs=[])
        dash.refresh()
        self.assertFalse(dash.items)
        self.assertNotIn('Copy', self.draw(dash))

    def test_status_split_and_zoom_keep_samples_and_selection(self):
        dash = self.open('status')
        screen = self.draw(dash, 100, 24)
        self.assertIn('Peak 57%', screen)
        self.assertIn('│', screen)
        event = (0, 3, 5, 0, curses.BUTTON1_CLICKED)
        with patch('console_monitor.curses.getmouse', return_value=event):
            dash.key(curses.KEY_MOUSE)
        self.assertEqual(dash.monitor.selected, 'Memory')
        self.assertNotIn('Peak', self.draw(dash, 48, 16))
        dash.key('\n')
        self.assertIn('Peak 41%', self.draw(dash, 24, 12))
        dash.key(curses.KEY_DOWN)
        self.assertIn('Home volume', self.draw(dash))
        self.assertTrue(dash.back())
        self.assertEqual(dash.monitor.selected, 'Disk')
        self.assertFalse(dash.back())
        self.assertEqual(len(dash.samples.series['Memory']), 48)
        self.fetch.assert_called_once_with(['status'])

    def test_graph_gaps_zero_and_rollover(self):
        dash = self.open('status')
        dash.key('\n')
        cpu = dash.samples.series['CPU']
        cpu.clear()
        self.assertIn('No readings yet', self.draw(dash))
        cpu.append(0)
        first = self.draw(dash, 24, 12)
        self.assertIn('0%', first)
        self.assertEqual(first.count('▁'), 1)
        cpu.extend([None, 100])
        # A second without a reading is a dot on the floor. Zero has a line of its own.
        self.assertIn('▁·█', self.draw(dash, 24, 12))
        cpu.extend([5] * 60)
        self.assertEqual(trace(dash.samples, 'CPU', 60)[0], [5] * 60)
        self.assertIn('Peak 5%', self.draw(dash, 124, 40))

    def test_disk_breakdown_is_local_and_preview_uses_only_samples(self):
        with patch('console_dashboard.shutil.disk_usage', side_effect=AssertionError), \
                patch('console_monitor.process_rows', side_effect=AssertionError):
            dash = self.open('status')
            dash.key('d')
            screen = self.draw(dash, 24, 12)
            for label in ('Home volume', '400 GiB', 'Used', 'Available', 'Reserved', '18.0 GiB'):
                self.assertIn(label, screen)
            dash.back()
            dash.key('p')
            self.assertIn('LumenMusic', self.draw(dash))
            self.assertNotIn('LumenMusic', repr(dash.data))
            self.assertTrue(dash.back())
            self.assertFalse(dash.monitor.processes)
        self.status.update(personal_login=True)
        with patch('console_dashboard.Path.read_text', side_effect=OSError), \
                patch('console_dashboard.shutil.disk_usage', return_value=NS(total=100, used=75, free=19)):
            dash.refresh()
            dash.key('d')
            self.assertIn('6.0%', self.draw(dash))

    def test_pause_keeps_polling_privacy_and_drops_data_when_locked(self):
        self.status.update(personal_login=True)
        with patch('console_dashboard.Samples.system') as system, \
                patch('console_monitor.process_rows', return_value=([], {'private': 1}, '')) as sample:
            dash = self.open('status')
            dash.key('p')
            dash.key(' ')
            dash.refresh()
            self.assertIn('Paused', self.draw(dash, 24, 12))
            self.assertIn('Resume', self.draw(dash, 24, 12))
            sample.assert_called_once()
            self.assertEqual(system.call_count, 1)
            self.assertEqual(self.fetch.call_count, 3)
            self.status['locked'] = True
            dash.refresh()
            self.assertIn('hidden', self.draw(dash))
            self.assertFalse(dash.monitor.previous)
            self.assertFalse(dash.monitor.paused)
            self.assertFalse(dash.monitor.processes)
            dash.key('p')
            sample.assert_called_once()
            self.status.update(locked=False, sharing=True)
            dash.refresh()
            self.assertIn('sharing', self.draw(dash))
            self.assertEqual(system.call_count, 1)

    def test_process_identity_sampling_and_sort(self):
        # Fields 3 to 24 from /proc/PID/stat. The process controls its own name.
        proc = self.root/'421'
        proc.mkdir()

        def write_stat(start, cpu):
            stats = ['S'] + ['0'] * 21
            stats[11], stats[17], stats[19], stats[21] = map(str, (cpu, 3, start, 10))
            (proc/'stat').write_text('421 (Sample)\n\x1b[0m) ' + ' '.join(stats))

        write_stat(9, 10)
        with patch('console_monitor.time.monotonic', return_value=1) as now:
            rows, before, _ = process_rows({}, self.root)
            self.assertTrue(rows[0].name.isprintable())
            self.assertIsNone(rows[0].cpu)
            self.assertEqual(rows[0].threads, 3)
            write_stat(9, 10+os.sysconf('SC_CLK_TCK'))
            now.return_value = 3
            rows, before, _ = process_rows(before, self.root)
            self.assertEqual(rows[0].cpu, 50)
            write_stat(14, 1204)
            now.return_value = 4
            rows, _, _ = process_rows(before, self.root)
            self.assertIsNone(rows[0].cpu)
        dash = self.open('status')
        dash.key('p')
        dash.key(curses.KEY_DOWN)
        monitor = dash.monitor
        selected = monitor.processes[monitor.index]
        dash.key('s')
        self.assertEqual(monitor.processes[monitor.index], selected)
        dash.refresh()
        self.assertEqual(monitor.processes[monitor.index], selected)
        self.assertIn(f'PID {selected.identity[0]}', self.draw(dash, 24, 12))

    def test_customize_panels_save_cancel_and_concurrent_change(self):
        dash = self.open('status')
        other = self.open('status')
        path = self.root/'lumenstep'/'console'/'dashboard.json'
        dash.key('c')
        dash.key(' ')
        dash.back()
        self.assertFalse(path.exists())
        dash.key('c')
        dash.key(curses.KEY_RIGHT)
        dash.key(curses.KEY_DOWN)
        dash.key(' ')
        dash.key('s')
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        reopened = self.open('status')
        self.assertEqual(reopened.monitor.visible[:2], ['Memory', 'CPU'])
        self.assertNotIn('Disk', reopened.monitor.visible)
        other.key('c')
        other.key('s')
        self.assertIn('Changed', self.draw(other))
        reopened.key('c')
        reopened.key('r')
        for _ in METRICS:
            reopened.key(' ')
            reopened.key(curses.KEY_DOWN)
        self.assertIn('Keep one panel visible', self.draw(reopened))
        reopened.key('r')
        reopened.key('s')
        self.assertEqual(self.open('status').monitor.visible, list(METRICS))

    def test_monitor_resize_sweep_and_resume(self):
        dash = self.open('status')
        for key in ('\n', 'p', 'd', 'c'):
            dash.key(key)
            for w in (24, 26, 30, 33, 49, 60, 82, 120, 180):
                for h in (12, 16, 25):
                    self.draw(dash, w, h)
            dash.back()
        original = dash.samples
        dash.key(' ')
        dash.key(' ')
        self.assertIsNot(dash.samples, original)

    def test_process_filter_returns_to_identity_and_sharing_forgets_query(self):
        dash = self.open('status')
        dash.key('p')
        dash.key(curses.KEY_DOWN)
        monitor = dash.monitor
        selected = monitor.processes[monitor.index]
        for key in '\x06music\n':
            dash.key(key)
        dash.refresh()
        self.assertEqual([p.name for p in monitor.processes], ['LumenMusic'])
        self.assertTrue(dash.back())
        self.assertEqual(selected, monitor.processes[monitor.index])
        for key in '\x06934':
            dash.key(key)
        self.assertEqual([p.name for p in monitor.processes], ['LumenMusic'])
        dash.key('6')
        self.assertIn('No processes', self.draw(dash, 24, 12))
        self.status['sharing'] = True
        dash.refresh()
        self.assertFalse(monitor.query)
        self.assertFalse(monitor.source)
        self.assertFalse(monitor.processes)
        self.assertFalse(monitor.origin)

    def test_invalid_panels_require_explicit_reset(self):
        path = self.root/'lumenstep'/'console'/'dashboard.json'
        path.parent.mkdir(parents=True, mode=0o700)
        path.write_text('["Memory","Memory"]')
        path.chmod(0o600)
        dash = self.open('status')
        self.assertEqual(dash.monitor.visible, list(METRICS))
        dash.key('c')
        dash.key('s')
        self.assertIn('reset', self.draw(dash))
        self.assertEqual(path.read_text(), '["Memory","Memory"]')
        dash.key('r')
        dash.key('s')
        self.assertIn('CPU', path.read_text())
