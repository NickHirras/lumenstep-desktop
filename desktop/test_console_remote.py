# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise SSH selection and the real nonblocking pipe with local test children."""
import curses
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli
import console_remote as remote
from console_tui import Console


class RemoteTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home),
                                     XDG_STATE_HOME=str(self.home), NO_COLOR='1', PATH='/usr/bin:/bin',
                                     LANG='C.UTF-8', clear=True))
        remote.change(['add', 'studio', 'alex@studio.test'])['apply']()

    def test_approved_private_bookmarks(self):
        add = remote.change(['add', 'lab', 'work-laptop'])
        self.assertEqual(list(remote.machines()), ['studio'])
        add['apply']()
        self.assertEqual(console_cli.candidates(['remote', 'doctor']), ('lab', 'studio'))
        self.assertEqual(console_cli.execute(['remote'])['machines']['lab'], 'work-laptop')
        self.assertRaises(ValueError, add['apply'])
        self.assertRaises(ValueError, console_cli.execute, ['remote', 'remove', 'studio'])
        path = self.home/'lumenstep/remotes/studio.json'
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        remove = remote.change(['remove', 'studio'])
        path.write_text('"other"')
        self.assertRaisesRegex(ValueError, 'changed', remove['apply'])
        self.assertRaisesRegex(ValueError, 'changed', remote.command, 'studio', 'alex@studio.test', ['doctor'])
        path.chmod(0o644)
        self.assertRaises(ValueError, remote.machines)

    def test_no_options_scripts_or_unreviewed_targets(self):
        for bad in ('-v', 'u@-bad', 'u@', 'a@b@c', 'name:password@host', 'x y', 'a;b', '../profile', 'x\n'):
            self.assertRaises(ValueError, remote.change, ['add', 'lab', bad])
        with patch('subprocess.Popen') as spawn:
            for args in (['doctor', 'studio', 'bad'], ['status', 'studio', 'x'], ['connect', 'studio'],
                         ['doctor', '../studio'], ['doctor', 'unknown'], ['run', 'studio']):
                self.assertRaises(ValueError, remote.handle, args)
            for env in ({'LUMEN_MCP_SESSION_TOKEN': 'agent'}, {'LUMEN_DESKTOP': '1'}):
                with patch.dict(os.environ, env), patch('console_cli.rpc', return_value={'sharing': True}):
                    self.assertRaises(ValueError, remote.handle, ['doctor', 'studio'])
            spawn.assert_not_called()
        argv = remote.command('studio', 'alex@studio.test', ['doctor', 'power'])
        self.assertEqual(argv[-6:], ['--', 'alex@studio.test', '/usr/bin/lumen', 'doctor', 'power', '--json'])
        self.assertEqual(argv[argv.index('-S') + 1], 'none')
        self.assertIn('-oBatchMode=yes', argv)
        self.assertIn('-oStrictHostKeyChecking=yes', argv)

    def child(self, code):
        return patch.object(remote, 'command', return_value=[sys.executable, '-I', '-c', code])

    def test_reports_and_errors(self):
        data = dict(lines=['hello\x1b[31m'], checks={'storage': {'free_bytes': 10}})
        with self.child(f'print({json.dumps(data)!r})'):
            result = console_cli.execute(['remote', 'doctor', 'studio', 'storage'])
            self.assertEqual(result['report']['checks'], data['checks'])
            self.assertNotIn('\x1b', ''.join(result['lines']))
        for code, error in [('print("x")', 'JSON'), ('print("x"*200000)', 'too large'),
                            ('raise SystemExit(255)', 'SSH failed'), ('raise SystemExit(127)', 'Install'),
                            ('print(\'{"error":"locked"}\')', 'locked')]:
            with self.child(code):
                self.assertRaisesRegex(ValueError, error, remote.handle, ['status', 'studio'])

    def test_diagnostic_shortcuts(self):
        panel = remote.Remotes([])
        with patch.object(panel, 'start') as start:
            for key, topic in zip('1234', ('storage', 'power', 'network', 'packages')):
                panel.key(key)
                start.assert_called_once_with(['doctor', topic])
                argv = remote.command(panel.name, panel.hosts[panel.name], start.call_args.args[0])
                self.assertEqual(argv[-3:], ['doctor', topic, '--json'])
                start.reset_mock()

    def test_switch_cancel_and_timeout(self):
        remote.change(['add', 'lab', 'lab.test'])['apply']()
        panel = remote.Remotes([])
        self.assertEqual(panel.name, 'lab')
        panel.key(curses.KEY_DOWN)
        with self.child('import time; time.sleep(30)'):
            panel.key('d')
            self.addCleanup(panel.close)
            proc = panel.probe.proc
            panel.key(curses.KEY_UP)
            self.assertEqual(panel.name, 'studio')
            panel.key('\x1b')
            self.assertIsNotNone(proc.poll())
            self.assertIsNone(panel.next_tick)
            panel.key('s')
            panel.probe.end = 0
            panel.refresh()
            self.assertIn('timed out', panel.reports['studio'][0])
        with self.child('print(\'{"lines":["healthy"]}\')'):
            panel.key('d')
            end = time.monotonic()+3
            while panel.probe and time.monotonic() < end:
                panel.refresh()
                time.sleep(.01)
            self.assertEqual(panel.reports['studio'][-1], 'healthy')
        panel.key(curses.KEY_UP)
        self.assertNotIn(panel.name, panel.reports)

    def test_review_and_paste(self):
        remote.change(['add', 'long', 'studio-' + 'a'*80 + '.test'])['apply']()
        screen = Mock()
        with patch('console_tui.execute', side_effect=RuntimeError('offline')):
            view = Console(screen)
            view.set_line('/remote connect long')
            view.submit()
            screen.getmaxyx.return_value = 12, 24
            view.draw()
            self.assertFalse(view.remotes.review_visible)
            view.key('y')
            self.assertTrue(view.remotes.review)
            view.key('\x1b')
            view.key('\x1b')
            view.set_line('/remote connect studio')
            view.submit()
            screen.getmaxyx.return_value = 20, 80
            view.draw()
            self.assertTrue(view.remotes.review_visible)
            with patch.object(view, 'external') as run:
                screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
                self.assertTrue(view.read_paste())
                run.assert_not_called()
                view.key('y')
                self.assertEqual(run.call_args.args[0][-2:], ['alex@studio.test', '/usr/bin/lumen'])
            view.key('\x1b')
            self.assertIsNone(view.remotes)
            self.assertEqual(view.history, [])
