# SPDX-License-Identifier: GPL-2.0-or-later
"""Check frozen Find result references against a disposable desktop."""
from datetime import datetime, timedelta
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_tui as tui


class References(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.status = dict(lines=['Desk'], sharing=False, personal=False, dnd=False)
        self.fetch = self.enterContext(patch('console_tui.execute', return_value=self.status))
        self.windows = [dict(id=3, app='Editor', title='Study A'), dict(id=8, app='Editor', title='Study B')]
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=lambda a: {
            'status': self.status, 'windows': dict(windows=self.windows, revision='current',
                views=[dict(w, desk=1, identity=str(w['id'])) for w in self.windows]),
            'apps': dict(apps=[dict(id='studio.desktop', name='Studio')]), 'settings': dict(pages=[]),
            'files': {}}[a[0]]))
        self.enterContext(patch('console_cli.execute', return_value=dict(threads=[])))
        self.view = tui.Console(Mock())
        self.view.screen.getmaxyx.return_value = 12, 24
        self.root = Path(home)/'Downloads'
        self.root.mkdir()
        self.view.project_root = self.root
        self.when = (datetime.now()-timedelta(days=1)).replace(hour=12).timestamp()
        for name in ('First.pdf', 'Second file.PDF', 'Other.txt', 'Today.pdf', 'secret.pdf'):
            self.add(name)
        (self.root/'Today.pdf').touch()

    def add(self, name):
        file = self.root/name
        file.write_bytes(b'sample')
        os.utime(file, (self.when, self.when))

    def submit(self, line):
        self.view.set_line(line)
        self.view.submit()

    def search(self, line='Find the PDF I downloaded yesterday'):
        self.submit(line)
        self.view.key('\x1b')
        self.assertIsNone(self.view.panel)
        self.assertTrue(self.view.matches)

    def test_same_day_keeps_original_order_selection_and_scope(self):
        v = self.view
        self.search()
        self.add('A new arrival.pdf')
        self.submit('Open the second one')
        v.draw()
        self.assertEqual(v.panel.row.label, 'Second file.PDF')
        v.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(v.read_paste())
        self.assertIsNotNone(v.panel)
        module = Mock()
        with patch.dict(sys.modules, console_explorer=module):
            v.key('y')
            module.open_document.assert_called_once_with(self.root/'Second file.PDF',
                                                        v.matches.identities[v.matches.rows[1].id])
        self.submit("Show me the folder it's in")
        self.assertEqual(v.panel.row.label, 'Second file.PDF')
        v.key('y')
        self.rpc.assert_any_call(['files', str(self.root/'Second file.PDF')])
        self.submit('What else did I download that day?')
        self.assertEqual({r.label for r in v.panel.rows}, {'A new arrival.pdf', 'First.pdf', 'Other.txt'})
        self.assertFalse(v.history)
        self.assertNotIn('Second file', str(v.rows))

    def test_changed_file_is_not_retargeted(self):
        self.search()
        self.submit('Reveal it')
        path = self.root/'First.pdf'
        path.unlink()
        path.symlink_to(self.root/'Other.txt')
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.view.key('y')
        self.assertFalse(any(call.args[0][0] == 'files' for call in self.rpc.call_args_list))
        self.assertIsNone(self.view.matches)

    def test_uncertain_targets_and_missing_references_stay_local(self):
        v = self.view
        with patch('console_requests._offer') as model:
            with self.assertRaisesRegex(ValueError, '/find'):
                self.submit('Open the second one')
            self.search()
            for text in ('Show the previous one', 'Open the third', 'Show the first window'):
                with self.assertRaises(ValueError):
                    self.submit(text)
            self.submit('open the last file')
            v.key('\x1b')
            self.assertEqual(v.matches.index, 0)
            self.submit('Reveal it')
            v.matches.expires = 0
            v.advance()
            self.assertIsNone(v.matches)
            self.assertIsNone(v.panel)
            model.assert_not_called()

    def test_privacy_recheck_at_dispatch_and_while_idle(self):
        v = self.view
        self.search()
        self.submit('Open it')
        self.status['sharing'] = True
        v.advance()
        self.assertIsNone(v.matches)
        self.assertIsNone(v.panel)
        self.status['sharing'] = False
        self.search()
        self.submit('Reveal it')
        v.private_check = 0
        v.advance()
        self.status['sharing'] = True
        with self.assertRaises(ValueError):
            v.key('y')
        self.assertIsNone(v.matches)

    def test_follow_windows_and_apps_by_identity(self):
        self.search('/find type:window study')
        self.windows.reverse()
        self.submit('Focus the second window')
        self.view.key('y')
        self.rpc.assert_any_call(['windows', 'layout', 'current', 'focus', '8'])
        self.submit('Switch to the previous one')
        self.windows[1]['title'] = 'New window'
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.view.key('y')
        self.view.stop()
        self.search('/find type:app studio')
        self.submit('Launch it')
        self.view.key('\x1b')
        self.assertFalse(any(call.args[0][0] == 'open' for call in self.rpc.call_args_list))
        self.submit('/clear')
        self.assertIsNone(self.view.matches)
