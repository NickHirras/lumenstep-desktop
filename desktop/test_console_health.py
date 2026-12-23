# SPDX-License-Identifier: GPL-2.0-or-later
"""Synthetic telemetry only, including the paths that read hardware on a real desktop."""
import curses
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli
import console_diagnose
import console_health as health
import console_local
import console_monitor


class HealthTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_STATE_HOME=str(self.root), clear=True))
        self.status = dict(personal_login=False, sharing=False, job_count=2)
        self.power = dict(profile='performance', profiles=['balanced', 'performance'],
                          profileEditable=True, powerWatts=21.1)
        self.enterContext(patch.object(console_cli, 'rpc', side_effect=self.fetch))
        self.live = self.enterContext(patch.object(health.Samples, 'system', side_effect=AssertionError))
        self.temperature = self.enterContext(patch.object(health, 'temperature', side_effect=AssertionError))
        self.processes = self.enterContext(patch.object(console_monitor, 'process_rows', side_effect=AssertionError))
        self.view = Mock()

    def fetch(self, argv):
        self.assertIn(argv, (['status'], ['power']))
        return self.status if argv == ['status'] else self.power

    def panel(self, *args):
        return health.Health(self.view, list(args))

    def draw(self, panel, height=32, width=110):
        output = []
        def put(y, x, text, style='text'):
            self.assertTrue(0 <= y < height and 0 <= x < width)
            output.append(text)
        panel.draw(self.view, put, height, width)
        return '\n'.join(output)

    def save(self, name):
        panel = self.panel('save', name)
        self.assertIn('Save snapshot', self.draw(panel))
        panel.key(self.view, 'y')
        self.assertIn(name, health.names())

    def test_diagnosis_and_reviewed_profile_change(self):
        question = 'Why is my laptop running hot today?'
        self.assertTrue(console_diagnose.matches(question))
        data = console_cli.execute(['diagnose', question])
        self.assertEqual(data['steps'], [['power', 'profile', 'balanced']])
        self.assertIn('Sample', data['lines'][0])
        self.assertIn('/health', data['lines'][-1])
        panel = self.panel()
        display = self.draw(panel)
        self.assertIn('System health', display)
        self.assertIn('LumenMusic', display)
        self.assertEqual(panel.key(self.view, 'b'), 'back')
        self.view.propose.assert_called_once_with(data['steps'], source='System health')
        self.assertFalse(self.view.planner.verify()['verified'])
        self.power.update(profile='balanced')
        self.assertTrue(self.view.planner.verify()['verified'])
        self.assertRaisesRegex(ValueError, 'changed', panel.key, self.view, 'b')
        self.assertFalse(console_cli.execute(['diagnose', question])['steps'])

    def test_processes_and_log_contents_never_leave_panel(self):
        self.status.update(personal_login=True)
        self.temperature.side_effect = None
        self.temperature.return_value = 76
        self.processes.side_effect = None
        self.processes.return_value = ([console_monitor.Process((3, 9), 'private-process', 'S', 1, 10, 233)], {}, '')
        raw = console_local.ABNORMAL_EXIT + b' private-username\n'
        folder = self.root/'lumenstep/logs/Test'
        folder.mkdir(parents=True)
        (folder/'session.log').write_bytes(raw)
        (folder.parent/'latest').symlink_to(folder)
        self.live.side_effect = None
        with patch.object(health.Samples, 'system', lambda s, b: s.preview()), patch('time.sleep'):
            panel = self.panel()
            self.assertIn('private-process', self.draw(panel))
            self.assertEqual(panel.data['snapshot']['exits'], 1)
            self.assertEqual(panel.data['snapshot']['heat'], 76)
            kind, question = panel.key(self.view, 'a')
            self.assertEqual(kind, 'chat')
            self.save('Baseline')
            path = self.root/'report.txt'
            export = self.panel('export', str(path))
            self.draw(export)
            export.key(self.view, 'y')
            cli = console_cli.execute(['health'])
            for text in (question, path.read_text(), json.dumps(cli),
                         (self.root/'lumenstep/health/Baseline.json').read_text()):
                self.assertNotIn('private-', text)
                self.assertNotIn(str(self.root), text)

    def test_demo_power_and_mouse_draft(self):
        self.power = dict(available=False)
        panel = self.panel()
        display = self.draw(panel)
        self.assertIn('11.8 W', display)
        self.assertIn('Balanced', display)
        self.assertIsNone(panel.key(self.view, 'b'))
        self.view.propose.assert_not_called()
        with patch('curses.getmouse', return_value=(0, 2, 30, 0, curses.BUTTON1_CLICKED)):
            self.assertEqual(panel.key(self.view, curses.KEY_MOUSE), ('draft', '/health save '))
        self.assertTrue(console_diagnose.matches('My laptop is overheating.'))

    def test_hidden_session_clears_pending_export_and_denies_apply(self):
        path = self.root/'summary.txt'
        panel = self.panel('export', str(path))
        self.draw(panel)
        self.status.update(sharing=True)
        self.assertRaises(ValueError, panel.key, self.view, 'y')
        panel.refresh()
        self.assertIsNone(panel.next_tick)
        self.assertNotIn('Battery rate', self.draw(panel))
        self.status.update(sharing=False)
        panel.key(self.view, 'y')
        self.assertFalse(path.exists())
        self.status.update(locked=True)
        self.assertRaises(ValueError, self.panel)
        self.assertFalse(console_cli.execute(['diagnose', 'hot'])['steps'])

    def test_snapshot_comparison_and_removal(self):
        self.assertTrue(console_cli.execute(['health', 'save', 'Old'])['preview'])
        self.assertEqual(health.names(), [])
        self.save('Old')
        self.power.update(powerWatts=14.1)
        self.save('New')
        self.assertRaises(ValueError, self.panel, 'save', 'Old')
        self.assertRaises(ValueError, self.panel, 'save', '../Test')
        data = health.handle(['compare', 'Old', 'New'])
        self.assertIn('(-7.0 W)', ' '.join(data['lines']))
        panel = self.panel('list')
        self.draw(panel)
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, '\r')
        self.assertIn('Old → Now', self.draw(panel))
        stale = self.panel('remove', 'Old')
        self.draw(stale)
        panel = self.panel('remove', 'Old')
        self.draw(panel)
        panel.key(self.view, 'y')
        self.assertEqual(health.names(), ['New'])
        self.save('Old')
        self.assertRaisesRegex(ValueError, 'changed', stale.key, self.view, 'y')
        damaged = self.root/'lumenstep/health/New.json'
        damaged.write_text('{"secret": "private"}')
        self.assertRaises(ValueError, health.handle, ['compare', 'New'])
        damaged.chmod(0o644)
        self.assertRaises(ValueError, health.handle, ['compare', 'New'])

    def test_compact_review_and_export_preserve_originals(self):
        path = self.root/'My report.txt'
        self.assertTrue(health.handle(['export', str(path)])['preview'])
        self.assertFalse(path.exists())
        panel = self.panel('export', str(path))
        self.draw(panel, 12, 24)
        panel.key(self.view, 'y')
        self.assertFalse(path.exists())
        for _ in range(20):
            if panel.can_confirm:
                break
            panel.key(self.view, curses.KEY_NPAGE)
            self.draw(panel, 12, 24)
        self.assertTrue(panel.can_confirm)
        path.write_text('keep')
        self.assertRaises(ValueError, panel.key, self.view, 'y')
        self.assertEqual(path.read_text(), 'keep')
        self.assertRaises(ValueError, self.panel, 'export', str(path))
        alias = self.root/'alias'
        alias.symlink_to(self.root)
        self.assertRaises(ValueError, self.panel, 'export', str(alias/'save.txt'))
        self.assertRaises(ValueError, self.panel, 'export', 'https://site.test/text.txt')
        self.assertRaises(ValueError, self.panel, 'export', '../other.txt')
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')

    def test_export_target_must_stay_in_place(self):
        target = self.root/'folder'
        target.mkdir()
        panel = self.panel('export', str(target/'report.txt'))
        self.draw(panel)
        target.rename(self.root/'moved')
        target.mkdir()
        self.assertRaisesRegex(ValueError, 'folder changed', panel.key, self.view, 'y')
        self.assertEqual(list(target.iterdir()), [])
