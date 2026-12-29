# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise submitted queries, frozen subsets and the two-document reader."""
import curses
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_find as find
import console_followup as follow
import console_library
import console_search as search
import console_tui as tui
from console_rich import width


class SearchTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_RUNTIME_DIR=home, NO_COLOR='1', clear=True))
        self.home = Path(home)
        self.state = dict(sharing=False, personal=True, dnd=False, lines=['Desk'])
        self.enterContext(patch('console_tui.execute', return_value=self.state))
        self.chat = dict(id='t-01234567', title='Launch checklist', provider='Local', running=False,
                         messages=[dict(role='user', text='December release private body')])
        self.data = {'windows': dict(windows=[]), 'apps': dict(apps=[]),
                     'settings': dict(pages=['desktop', 'sound', 'appearance', 'wallpaper', 'region', 'clock', 'lock', 'ai', 'actions']),
                     '_find': dict(results=[]), 'status': self.state}
        def rpc(args):
            if args[0] == '_chat':
                self.assertEqual(args[1:3], ['library', 'chats'])
                return console_library._snapshot(Mock(threads=[self.chat]), 'chats', args[3])
            return self.data[args[0]]
        self.calls = self.enterContext(patch('console_cli.rpc', side_effect=rpc))
        self.view = tui.Console(Mock())
        self.view.project_root = self.home

    def add(self, name, day):
        path = self.home/('December release ' + name)
        path.write_text(name + '\n' + 'Line\n'*32)
        os.utime(path, (day*86400, day*86400))
        return path

    def draw(self, w=100, h=20):
        parts = []
        def put(y, x, text, style='text'):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x + width(text), w)
            parts.append(text)
        self.view.panel.draw(self.view, put, h, w)
        return ' '.join(parts)

    def search(self):
        self.assertTrue(find.route(self.view, 'Find everything related to the December release.'))
        self.assertEqual(self.view.panel.browser.query, 'December release')

    def pair(self):
        self.add('A.txt', 5)
        self.second = self.add('B.md', 8)
        self.first = self.add('C.txt', 9)
        self.add('D.jpg', 10)
        self.search()
        self.view.key('\x1b')
        expires = self.view.matches.expires
        self.add('New.txt', 12)
        with patch('os.scandir', side_effect=AssertionError):
            self.assertTrue(follow.route(self.view, 'Just show me the documents.'))
            self.assertIn('Documents', self.draw(24, 12))
            self.view.panel.paste('type:md')
            self.assertEqual(len(self.view.panel.browser.visible), 1)
            self.view.key('\x15')
            self.view.panel.refresh()
            self.assertEqual(len(self.view.panel.browser.visible), 3)
            self.view.key('\x1b')
        self.assertEqual(self.view.matches.expires, expires)
        self.assertIn('two newest', self.view.matches.hint)
        self.assertTrue(follow.route(self.view, 'Open the two most recent ones side by side.'))
        self.assertEqual([row.id[1] for row, _ in self.view.panel.targets], [str(self.first), str(self.second)])

    def test_private_state_clears_pair_subset_and_ranking(self):
        self.pair()
        v = self.view
        v.key('y')
        v.find_recent.append(('files', str(self.first)))
        self.state['protected'] = True
        v.private_check = 0
        v.advance()
        self.assertIsNone(v.panel)
        self.assertIsNone(v.matches)
        self.assertFalse(v.find_recent)
        self.assertFalse(v.navigation.past)
        self.assertFalse(v.history)

    def test_scope_review_and_reader(self):
        v = self.view
        self.pair()
        self.assertIn('Open both', self.draw())
        v.key('\n')
        v.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(v.read_paste())
        self.assertFalse(v.panel.panes)
        v.key('\x1b')
        self.assertIsNone(v.panel)
        follow.route(v, 'Open the two newest documents side-by-side')
        v.key('y')
        self.assertIn('B.md', self.draw())
        self.assertIn('C.txt', self.draw())
        v.key(curses.KEY_DOWN)
        self.assertEqual([p.scroll for p in v.panel.panes], [1, 0])
        v.key('\t')
        self.assertIn('Right', self.draw(24, 12))
        self.assertNotIn('C.txt', self.draw(24, 12))
        self.draw()
        with patch('curses.getmouse', return_value=(0, 6, 4, 0, curses.BUTTON1_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.assertEqual(v.panel.focus, 0)
        self.state['sharing'] = True
        v.private_check = 0
        v.advance()
        self.assertIsNone(v.panel)
        self.assertIsNone(v.matches)
        self.assertFalse(v.history)
        self.assertNotIn('December', str(v.rows))

    def test_changed_second_document_stops_both(self):
        self.pair()
        self.second.write_text('changed')
        with patch('console_quicklook.QuickLook') as preview, self.assertRaisesRegex(ValueError, 'changed'):
            self.view.key('y')
        preview.assert_not_called()
        self.assertFalse(self.view.panel.panes)

    def test_change_during_preview_exposes_neither_file(self):
        from console_quicklook import QuickLook
        self.pair()

        def read(path, expected):
            preview = QuickLook(path, expected=expected)
            if path == str(self.second):
                self.first.write_text('changed')
            return preview

        with patch('console_quicklook.QuickLook', side_effect=read), self.assertRaisesRegex(ValueError, 'changed'):
            self.view.key('y')
        self.assertFalse(self.view.panel.panes)

    def test_narrowed_action_rechecks_identity(self):
        path = self.add('Report.txt', 2)
        self.search()
        self.view.key('\x1b')
        follow.route(self.view, 'Only documents')
        path.unlink()
        path.symlink_to(self.home)
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.view.key('\n')
        self.assertIsNone(self.view.matches)

    def test_unsupported_newest_does_not_choose_a_different_pair(self):
        self.add('A.md', 1)
        self.add('B.md', 2)
        self.add('New.docx', 3)
        self.search()
        self.view.key('\x1b')
        with self.assertRaisesRegex(ValueError, 'Narrow'):
            follow.route(self.view, 'Open the two newest ones side by side')
        with self.assertRaisesRegex(ValueError, 'both formats'):
            follow.route(self.view, 'Open the two newest documents side by side')
        with self.assertRaisesRegex(ValueError, 'No such'):
            follow.route(self.view, 'Only PDFs')

    def test_settings_aliases_do_not_duplicate_destinations(self):
        for query, page in (('wallpaper', 'appearance'), ('clock', 'region'), ('session restore', 'lock'), ('dock', 'desktop')):
            self.assertTrue(find.route(self.view, 'Find settings for ' + query))
            self.assertEqual([row.id for row in self.view.panel.browser.visible], [('settings', 'open', page)], query)
            self.view.key('\x1b')

    def test_settings_conversation_identity_and_explicit_scope(self):
        self.assertTrue(find.route(self.view, 'Find settings for dark mode'))
        self.assertIn('light or dark mode', self.draw().lower())
        self.assertEqual(self.view.panel.browser.selected, ('settings', 'open', 'appearance'))
        self.view.key('\x1b')
        self.search()
        self.assertIn('Match in conversation text', self.draw())
        self.assertNotIn('private body', repr(self.view.panel.browser.visible))
        self.view.key(curses.KEY_RIGHT)
        self.chat['title'] = 'Renamed'
        self.assertIsNone(self.view.panel.key(self.view, '\n'))
        self.assertFalse(self.view.panel.browser.stack)
        self.assertIsNone(self.view.panel.browser.selected)
        self.view.key('\x15')
        self.calls.reset_mock()
        self.view.panel.paste('type:chat December release')
        self.calls.assert_not_called()
        self.view.panel.refresh()
        self.assertFalse(self.view.panel.browser.visible)
        self.assertTrue(all(c.args[0][-1] != 'December release' for c in self.calls.call_args_list))
        self.view.key('\x12')
        self.assertEqual(len(self.view.panel.browser.visible), 1)
        self.view.key('x')
        self.assertFalse(self.view.panel.conversations)

    def test_group_filter_and_record_inspector(self):
        v = self.view
        self.add('Test.txt', 1)
        self.data['_find']['results'] = [
            dict(kind='event', title='Release meeting', subtitle='Calendar · December 19', id='event1',
                 snippet='December release meeting'),
            dict(kind='contact', title='Release team', subtitle='Contacts', id='contact1',
                 snippet='December release team'),
            dict(kind='mail', title='Release checklist', subtitle='Mail · Ada', id='mail1',
                 snippet='December release · proof ready token=private-value')]
        self.search()
        v.key(curses.KEY_END)
        v.key('\x0f')
        self.assertIn('proof ready', self.draw())
        self.assertNotIn('private-value', self.draw())
        self.draw(24, 12)
        v.key('\x1b')
        v.key('\x1b')
        self.assertNotIn('proof ready', repr(v.matches))
        self.assertNotIn('mail1', repr(v.matches))
        self.assertNotIn('Launch checklist', repr(v.matches))
        self.assertTrue(follow.route(v, 'Just show me the documents'))
        self.assertEqual([r.label for r in v.panel.browser.visible], ['December release Test.txt'])
        v.key('\x1b')
        self.search()
        v.key(curses.KEY_END)
        v.key(curses.KEY_RIGHT)
        v.key(curses.KEY_END)
        v.key('\n')
        self.assertEqual(v.panel.browser.query, 'type:mail December release')
        self.assertEqual(len(v.panel.browser.visible), 1)
        v.key('\x0f')
        self.state['protected'] = True
        v.panel.refresh()
        self.assertIsNone(v.panel.inspector)
        self.assertNotIn('proof ready', self.draw())

    def test_pdf_reader_and_new_page_identity(self):
        import cairo
        v = self.view
        for name in ('A.pdf', 'B.pdf'):
            path = self.add(name, 2)
            surface = cairo.PDFSurface(str(path), 200, 240)
            context = cairo.Context(surface)
            for page in ('Draft', 'Approved'):
                context.move_to(20, 20)
                context.show_text(page)
                context.show_page()
            surface.finish()
            os.utime(path, (86400, 86400))
        self.search()
        v.key('\x1b')
        self.assertTrue(follow.route(v, 'Open the two most recent PDFs side by side'))
        v.key('y')
        self.assertEqual([p.path.name[-5:] for p in v.panel.panes], ['A.pdf', 'B.pdf'])
        self.assertIn('1/2', self.draw())
        v.key(curses.KEY_NPAGE)
        self.assertEqual([p.number for p in v.panel.panes], [2, 1])
        v.key('\t')
        self.draw(24, 12)
        path.write_text('replacement')
        with self.assertRaisesRegex(ValueError, 'changed'):
            v.key(curses.KEY_NPAGE)

    def test_expiring_subset_does_not_refresh_into_a_new_search(self):
        self.add('Notes.md', 5)
        self.search()
        self.view.key('\x1b')
        follow.route(self.view, 'Only notes')
        self.view.matches.expires = 0
        panel = self.view.panel
        panel.refresh()
        self.assertFalse(panel.rows)
        self.assertFalse(panel.browser.visible)
        self.assertIsNone(panel.results)
        self.assertIn('expired', self.draw())
        self.view.key('\x1b')
        self.assertIsNone(self.view.matches)

    def test_explicit_grammar_and_privacy(self):
        for phrase in ('/find report', 'Tell me about the release', 'Find the PDF I downloaded yesterday'):
            self.assertIsNone(search.request(phrase))
        for phrase in ('Find report and open Terminal', 'Search for password=abc', 'Find one\ntwo'):
            with self.assertRaises(ValueError):
                search.request(phrase)
        self.assertEqual(search.request('Search my desktop for notes about the project'), 'type:notes project')
        self.assertEqual(search.request('Find calendar events about a launch'), 'type:calendar a launch')
        self.state['protected'] = True
        self.calls.reset_mock()
        find.route(self.view, 'Find everything related to the December release')
        self.assertTrue(self.view.panel.hidden)
        self.assertFalse(self.view.panel.browser.query)
        self.calls.assert_called_once_with(['status'])
        self.state.update(protected=False, personal=False)
        self.search()
        self.assertFalse(self.view.panel.browser.visible)
        self.assertTrue(all(c.args[0][-1] != 'December release' for c in self.calls.call_args_list))


if __name__ == '__main__':
    unittest.main()
