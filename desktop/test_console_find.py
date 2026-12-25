# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable file names, workflows and a synthetic desktop connection."""
import curses
from datetime import date, datetime
import os
from pathlib import Path
import shlex
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Palette
import console_cli
from console_find import Find
from console_lists import Command
from console_rich import width
import console_recall
import console_requests
import recall
import console_workflows as workflows


class FindTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_CONFIG_HOME=root, XDG_STATE_HOME=root,
                                     LUMEN_MCP_SESSION_TOKEN='', NO_COLOR='1'))
        for name in ('LUMEN_READER_DATA_DIR', 'LUMEN_RECORDER_DATA_DIR', 'LUMEN_MAIL_LOCAL_DIR'):
            os.environ.pop(name, None)
        self.root = Path(root)
        self.view = SimpleNamespace(project_root=self.root, palette=Palette('mono'), screen=Mock())
        self.file = self.root/'Documents'/"Design team's notes.md"
        self.file.parent.mkdir()
        self.file.write_text('Never read this')
        workflows.save('Design review', [['open', 'Private workflow step']])
        self.data = {
            'status': dict(sharing=False),
            'windows': dict(windows=[dict(id=9, app='Editor', title='Design 指南', workspace=2)]),
            'apps': dict(apps=[dict(id="Studio's.desktop", name='Designer')]),
            'settings': dict(pages=['design', 'sound'], settings={'password': 'Private value'}),
            '_chat': dict(threads=[dict(id='t-01234567', title='Design chat', text='Private message')]),
        }
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=lambda argv: self.data[argv[0]]))

    def draw(self, panel, h=25, w=80):
        lines = []
        def put(y, x, value, style='text'):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x + width(value), w)
            lines.append(value)
        panel.draw(self.view, put, h, w)
        return '\n'.join(lines)

    def test_grouped_actions_are_bound_to_ids_and_use_interactive_review(self):
        with patch('builtins.open', side_effect=AssertionError), patch('console_workflows.load', side_effect=AssertionError):
            panel = Find(self.view, ['DeSiGn'])
            rendered = self.draw(panel)
        for group in ('WINDOWS', 'FILES', 'APPLICATIONS', 'SETTINGS', 'CONVERSATIONS', 'WORKFLOWS'):
            self.assertIn(group, rendered)
        self.assertNotIn('Private', rendered)
        self.assertNotIn('DeSiGn', str(self.rpc.call_args_list))
        for argv in [('windows', 'focus', '@9'), ('files', str(self.file)), ('open', "@Studio's.desktop"),
                     ('settings', 'open', 'design'), ('chat', 't-01234567'), ('run', 'Design review')]:
            self.assertEqual(panel.key(self.view, '\t'), ('run', Command(argv, draft=True)))
            result = panel.key(self.view, '\n')
            self.assertEqual(result, ('run', Command(argv)))
            self.assertEqual(shlex.split(result[1].line[1:]), list(argv))
            panel.key(self.view, curses.KEY_DOWN)
        with patch('console_workflows.apply', side_effect=AssertionError):
            self.assertEqual(console_cli.execute(list(argv), interactive=True)['steps'],
                             [['open', 'Private workflow step']])

    def test_keyboard_mouse_and_stale_menu(self):
        self.data['apps']['apps'].append(dict(id='second.desktop', name='Designer'))
        panel = Find(self.view, ['designer'])
        self.draw(panel, 12, 24)
        first, second = panel.browser.cells
        def mouse(y, event):
            with patch('curses.getmouse', return_value=(0, 4, y, 0, event)):
                return panel.key(self.view, curses.KEY_MOUSE)
        self.assertIsNone(mouse(second, curses.BUTTON1_CLICKED))
        self.assertEqual(panel.browser.index, 1)
        mouse(first, curses.BUTTON4_PRESSED)
        self.assertEqual(panel.browser.index, 0)
        self.assertEqual(mouse(second, curses.BUTTON1_DOUBLE_CLICKED),
                         ('run', Command(('open', '@second.desktop'))))
        panel.key(self.view, curses.KEY_RIGHT)
        self.assertIn('Edit command', self.draw(panel, 12, 24))
        self.assertIsNone(panel.key(self.view, curses.KEY_RIGHT))
        self.data['apps']['apps'].reverse()
        panel.refresh()
        self.assertEqual(panel.browser.index, 0)
        panel.key(self.view, curses.KEY_DOWN)
        self.assertEqual(panel.key(self.view, '\n'), ('run', Command(('open', '@second.desktop'), True)))
        self.data['apps']['apps'].pop(0)
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertFalse(panel.browser.stack)
        self.assertEqual(panel.browser.index, -1)
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')

    def test_filter_paste_and_back(self):
        panel = Find(self.view, [])
        for key in '指南':
            panel.key(self.view, key)
        self.assertIn('指南', self.draw(panel, 12, 24))
        panel.key(self.view, curses.KEY_RIGHT)
        panel.paste('ignored\n')
        self.assertIsNone(panel.key(self.view, '\x1b'))
        self.assertEqual(panel.browser.query, '指南')
        panel.key(self.view, '\x15')
        panel.paste('t-01234567')
        self.assertEqual(panel.browser.selected, ('chat', 't-01234567'))
        panel.paste('x'*150)
        self.assertEqual(len(panel.browser.query), 128)
        self.assertIn('No matches', self.draw(panel, 12, 24))
        self.assertEqual(panel.key(self.view, curses.KEY_LEFT), 'back')
        panel.close()
        self.assertIsNone(panel.next_tick)
        self.assertFalse(panel.browser.visible)

    def test_bounded_scan_and_compact_navigation_across_sections(self):
        downloads = self.root/'Downloads'
        downloads.mkdir()
        for i in range(270):
            (downloads/f'File {i}').touch()
        panel = Find(self.view, [])
        self.assertEqual(sum(row.detail == 'Downloads' for row in panel.browser.visible), 256)
        self.rpc.reset_mock()
        panel.paste('design')
        for i in range(6):
            self.draw(panel, 12, 24)
            self.assertIn(i, panel.browser.cells.values())
            panel.key(self.view, curses.KEY_DOWN)
        self.rpc.assert_not_called()
        panel.key(self.view, curses.KEY_RIGHT)
        panel.key(self.view, curses.KEY_DOWN)
        self.assertEqual(panel.key(self.view, '\n'), ('run', Command(('workflow', 'show', 'Design review'))))

    def test_sharing_lock_loss_of_connection_and_recovery(self):
        panel = Find(self.view, ['指南'])
        panel.key(self.view, curses.KEY_RIGHT)
        self.draw(panel)
        self.data['status'].update(sharing=True, presentation=['titles', 'dashboards'])
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertIn('Hidden while sharing', self.draw(panel))
        self.assertFalse(panel.browser.stack or panel.browser.query or panel.browser.cells)
        self.assertFalse(panel.browser.spec.rows)
        with patch('os.scandir', side_effect=AssertionError):
            for state in ({}, dict(sharing=False, locked=True), dict(sharing=0), dict(sharing=False, redacted=True)):
                self.data['status'] = state
                panel.refresh()
                self.assertTrue(panel.hidden)
            with patch('console_cli.rpc', side_effect=RuntimeError('Private error')):
                panel.refresh()
                self.assertNotIn('Private', self.draw(panel))
            with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='active'):
                self.data['status'] = dict(sharing=False)
                panel.refresh()
                self.assertTrue(panel.hidden)
        self.data['_chat']['redacted'] = True
        panel.refresh()
        self.assertFalse(panel.browser.visible)
        self.data['_chat']['redacted'] = False
        panel.refresh()
        self.assertTrue(panel.browser.visible)
        self.assertFalse(panel.browser.query)
        self.data['status']['sharing'] = True
        panel.refresh()
        self.assertNotIn('Design', self.draw(panel))

    def test_partial_results_redaction_and_no_symlinks(self):
        del self.data['apps']
        self.data['windows']['windows'][0]['title'] = 'Design password=secret-value'
        self.data['_chat']['threads'][0]['title'] = 'Design token=secret-value'
        (self.root/'Downloads').symlink_to(self.file.parent)
        (self.root/'Design alias').symlink_to(self.file)
        (self.root/'.Design hidden').touch()
        (self.root/'Design token=secret-value').touch()
        os.mkfifo(self.root/'Design pipe')
        panel = Find(self.view, ['design'])
        self.assertIn('Unavailable', self.draw(panel))
        self.assertNotIn('secret-value', repr(panel.browser.visible))
        self.assertEqual([r.id for r in panel.browser.visible if r.id[0] == 'files'], [('files', str(self.file))])
        panel.key(self.view, curses.KEY_DOWN)
        self.file.unlink()
        self.file.symlink_to(self.root/'Design pipe')
        self.assertIsNone(panel.key(self.view, '\t'))
        self.assertIsNone(panel.browser.selected)

    def test_recursive_type_fuzzy_space_details_recent_and_quick_look(self):
        folder = self.file.parent/'Study'/'2026'
        folder.mkdir(parents=True)
        first, second = folder/'Annual report.md', folder/'Annual revision.MD'
        for path in (first, second, folder/'Annual report.txt', folder/'Annual password.md'):
            path.touch()
        (folder/'Loop').symlink_to(self.root)
        panel = Find(self.view, ['type:MD', 'anl'])
        for key in ' re':
            panel.key(self.view, key)
        self.assertEqual(panel.browser.query, 'type:MD anl re')
        self.assertEqual([r.label for r in panel.browser.visible], [first.name, second.name])
        self.assertIn('DETAILS', self.draw(panel, 18, 110))
        panel.key(self.view, '\x10')
        self.assertNotIn('DETAILS', self.draw(panel, 18, 110))
        panel.key(self.view, curses.KEY_DOWN)
        panel.key(self.view, curses.KEY_RIGHT)
        self.assertIn('Quick Look', self.draw(panel, 12, 24))
        panel.key(self.view, curses.KEY_DOWN)
        self.assertEqual(panel.key(self.view, '\n'), ('preview', str(second)))
        panel.close()
        panel = Find(self.view, ['type:md', 'annual'])
        self.assertEqual(panel.browser.selected, ('files', str(second)))
        self.assertEqual(panel.key(self.view, '\x0f'), ('preview', str(second)))
        second.unlink()
        second.write_text('replacement')
        self.assertIsNone(panel.key(self.view, '\x0f'))
        self.assertIsNone(panel.browser.selected)

    def test_nested_link_hidden_and_depth(self):
        folder = self.file.parent
        for i in range(6):
            folder = folder/str(i)
            folder.mkdir()
            (folder/f'April{i}.pdf').touch()
        for name in ('.hidden', 'keyrings', 'node_modules'):
            sub = self.root/name
            sub.mkdir()
            (sub/'April.pdf').touch()
        (self.root/'Alias').symlink_to(self.file.parent)
        self.view.project_root = self.root/'Alias'/'0'
        panel = Find(self.view, ['April', 'type:pdf'])
        self.assertEqual([r.label for r in panel.browser.visible], [f'April{i}.pdf' for i in range(4)])

    def test_download_request_stays_within_the_calendar_day_and_downloads(self):
        view = self.view
        view.record, view.sweep, view.set_line = False, Mock(), Mock()
        self.data['status']['personal'] = True
        downloads = self.root/'Downloads'
        (downloads/'Nested').mkdir(parents=True)
        start = datetime(2026, 12, 31).timestamp()
        end = datetime(2027, 1, 1).timestamp()
        for name, stamp in [('First.pdf', start), ('Nested/Last.PDF', end - 1), ('Later.pdf', end),
                            ('Earlier.pdf', start - 1), ('Report.pdf.txt', start), ('.hidden.pdf', start),
                            ('token.pdf', start), ('../Documents/Elsewhere.pdf', start)]:
            path = downloads/name
            path.touch()
            os.utime(path, (stamp, stamp))
        (downloads/'Link.pdf').symlink_to(downloads/'First.pdf')
        (downloads/'Linked').symlink_to(self.file.parent)
        for text in ('Find the PDF I downloaded yesterday', 'find PDFs in Downloads yesterday',
                     'Show yesterday’s downloaded PDFs', 'Find the PDF from yesterday in Downloads',
                     'Could you show me the PDFs that I downloaded yesterday?'):
            with patch('console_requests.date', wraps=date) as clock, patch('builtins.open', side_effect=AssertionError):
                clock.today.return_value = date(2027, 1, 1)
                self.assertTrue(console_requests.route(view, text))
            panel = view.panel
            self.assertIn('PDFs modified 2026-12-31', self.draw(panel))
            self.assertIn('Modified 2026-12-31', self.draw(panel, 12, 24))
            self.assertEqual([r.label for r in panel.rows], ['First.pdf', 'Last.PDF'])
        self.assertIn('Quick Look', self.draw(panel, 18, 120))
        self.assertIn('preview', dict(panel.browser.actions()).values())
        self.assertEqual(panel.key(view, '\x0f'), ('preview', str(downloads/'First.pdf')))
        panel.paste('Last')
        panel.refresh()
        self.assertEqual([r.label for r in panel.browser.visible], ['Last.PDF'])
        panel.key(view, '\x15')
        self.assertEqual(len(panel.browser.visible), 2)
        os.utime(downloads/'First.pdf', (end, end))
        self.assertIsNone(panel.key(view, '\n'))
        self.assertIsNone(panel.browser.selected)
        self.data['status']['sharing'] = True
        panel.refresh()
        self.assertFalse(panel.rows)
        self.data['status']['sharing'] = False
        panel.refresh()
        self.assertEqual([r.label for r in panel.rows], ['Last.PDF'])
        (downloads/'Nested'/'Last.PDF').unlink()
        panel.refresh()
        self.assertIn('No matches', self.draw(panel))
        self.assertFalse(panel.browser.visible)
        self.assertTrue(all(c.args[0] == ['status'] for c in self.rpc.call_args_list))

    def service(self):
        from actions_broker import ActionsBroker
        runtime = self.root/'run'
        runtime.mkdir()
        actions = SimpleNamespace(personal=True, runtime=runtime, lock_path=runtime/'locked',
                                  selection_meta={})
        actions._search_allowed = lambda query: ActionsBroker._search_allowed(actions, query)
        desk = SimpleNamespace(clipboard=SimpleNamespace(actions=actions),
                               notifications=SimpleNamespace(private=lambda: self.data['status']['sharing']))
        self.data['status']['personal'] = True
        self.rpc.side_effect = lambda argv: (console_recall.handle(desk, argv[1:])
                                             if argv[0] == '_find' else self.data[argv[0]])
        return actions

    def test_cached_content_and_exact_record_bridge(self):
        actions = self.service()
        self.file.write_text('quartz token=private-value')
        for name, content in (
                ('GNUstep/Library/LumenCalendar/Work.ics',
                 'BEGIN:VEVENT\nUID:ev-1\nSUMMARY:Workshop\nDESCRIPTION:quartz\nEND:VEVENT\n'),
                ('GNUstep/Library/LumenContacts/Book.vcf',
                 'BEGIN:VCARD\nUID:c-1\nFN:Ada\nORG:Quartz\nEND:VCARD\n'),
                ('Mailboxes/Inbox',
                 'From a@example.invalid Mon Dec 14 10:00:00 2026\nSubject:Invoice\n\nQuartz\n')):
            path = self.root/name
            path.parent.mkdir(parents=True)
            path.write_text(content)
        pdf = self.file.with_name('Scan.pdf')
        pdf.write_bytes(b'%PDF')
        index = recall.RecallIndex(runtime_dir=actions.runtime, personal=True)
        self.addCleanup(index.close)
        with patch('lumen_mcp.extract_pdf_pages_text', return_value=(1, [(1, 'quartz')])):
            self.assertTrue(index.refresh(time_budget_ms=1000)['complete'])
        with patch.object(recall.RecallIndex, 'refresh', side_effect=AssertionError), \
                patch.object(recall.RecallIndex, '_connect', side_effect=AssertionError):
            panel = Find(self.view, ['quartz'])
            self.assertEqual([r.id[0] for r in panel.browser.visible],
                             ['files', 'files', 'event', 'contact', 'mail'])
            self.assertNotIn('private-value', repr(panel.browser.visible))
            self.assertNotIn('ev-1', repr(panel.browser.visible))
            index.close()
            before = {p: p.stat().st_mtime_ns for p in index.state_dir.iterdir()}
            panel = Find(self.view, ['type:pdf', 'quartz'])
            self.assertEqual(panel.browser.selected, ('files', str(pdf)))
            self.assertIn('Page 1', self.draw(panel, 16, 110))
            panel = Find(self.view, ['type:note', 'quartz'])
            self.assertIn('[redacted]', self.draw(panel, 20, 110))
            self.file.write_text('changed')
            self.assertIsNone(panel.key(self.view, '\x0f'))
            self.assertFalse(panel.browser.visible)
            self.assertEqual(before, {p: p.stat().st_mtime_ns for p in index.state_dir.iterdir()})
        with patch('recall.activate_deep_link_outcome', return_value={'ok': True}) as activate:
            self.assertFalse(console_cli.rpc(['_find', 'quartz', 'event', '/open Terminal'])['opened'])
            activate.assert_not_called()
            panel = Find(self.view, ['type:calendar', 'quartz'])
            self.assertIsNone(panel.key(self.view, '\t'))
            self.assertEqual(panel.key(self.view, '\n'), 'back')
            outcome = activate.call_args.args[0]
            self.assertEqual((outcome['action'], outcome['event_id']), ('open_calendar', 'ev-1'))
            self.assertNotIn('query', outcome)
            panel = Find(self.view, ['type:mail', 'quartz'])
            (self.root/'Mailboxes/Inbox').unlink()
            self.assertIsNone(panel.key(self.view, '\n'))
            activate.assert_called_once()

    def test_cache_never_repairs_unsafe_or_damaged_files(self):
        self.service()
        db = self.root/'lumenstep/recall.sqlite3'
        db.parent.chmod(0o700)
        db.write_bytes(b'not a database')
        db.chmod(0o644)
        self.assertEqual(console_cli.rpc(['_find', 'design', ''])['results'], [])
        db.chmod(0o600)
        panel = Find(self.view, ['design'])
        self.assertIn('Unavailable · Recall', self.draw(panel))
        self.assertEqual(db.read_bytes(), b'not a database')
        self.assertEqual(list(db.parent.glob('recall*')), [db])
        self.assertEqual(panel.browser.selected, ('windows', 'focus', '@9'))

    def test_missing_index_privacy_and_late_results(self):
        actions = self.service()
        db = self.root/'lumenstep/recall.sqlite3'
        panel = Find(self.view, ['quartz'])
        self.assertFalse(db.exists())
        with patch('recall.search_desktop_recall') as search:
            for field in ('protected', 'sharing', 'locked', 'preview'):
                actions.selection_meta['protected'] = field == 'protected'
                self.data['status']['sharing'] = field == 'sharing'
                actions.personal = field != 'preview'
                if field == 'locked':
                    actions.lock_path.touch()
                self.assertTrue(console_cli.rpc(['_find', 'quartz', ''])['redacted'])
                actions.lock_path.unlink(missing_ok=True)
            search.assert_not_called()
            actions.personal = True
            panel.key(self.view, '\x15')
            panel.paste('Design')
            panel.key(self.view, curses.KEY_DOWN)
            target = panel.browser.selected
            search.return_value = [dict(kind='contact', title='Design Studio', subtitle='Contacts',
                                        item_id='c1', snippet='Design')]
            search.assert_not_called()
            panel.refresh()
            self.assertEqual(panel.browser.selected, target)
            self.assertIn('Design Studio', self.draw(panel))
            panel.key(self.view, 'x')
            self.assertNotIn('Design Studio', self.draw(panel))


if __name__ == '__main__':
    unittest.main()
