# SPDX-License-Identifier: GPL-2.0-or-later
"""Fictional desktop, disposable documents and a local, unsent chat."""
import curses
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

import console_pins as pins
import console_pins_docs as docs
import console_tui as tui
from test_preview_ocr import write_pdf


class PinTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_RUNTIME_DIR=str(self.home),
                                     NO_COLOR='1', clear=True))
        self.downloads = self.home/'Downloads'
        self.documents = self.home/'Documents'
        self.downloads.mkdir()
        self.documents.mkdir()
        self.status = dict(lines=['Sample'], sharing=False, personal=False, dnd=False)
        self.apps = [dict(id='editor', name='Editor'), dict(id='sample', name='Other')]
        self.windows = [dict(id=3, app='Editor', title='Personal document', workspace=1)]
        self.layout = [dict(id=3, app='Editor', desk=1, identity='first', focused=True)]
        self.enterContext(patch('console_tui.execute', return_value=self.status))
        self.enterContext(patch('console_cli.execute', return_value=dict(threads=[])))
        self.enterContext(patch('console_cli.rpc', side_effect=self.rpc))
        self.chat = self.enterContext(patch('console_chat.rpc', return_value=dict(
            id='sample', revision='r1', mode='safe', running=False, problem='')))
        self.view = tui.Console(Mock())
        self.view.screen.getmaxyx.return_value = 12, 24
        self.view.project_root = self.downloads

    def rpc(self, args):
        return {'status': self.status, 'apps': dict(apps=self.apps), 'workspace': dict(workspaces=[]),
                'windows': dict(windows=self.windows, revision='r1', views=self.layout,
                                active=1, desks=[dict(id=1)]),
                'settings': dict(pages=[])}[args[0]]

    def open(self, command=''):
        self.view.panel = pins.Pins(self.view, command.split())
        return self.view.panel

    def ask(self, request):
        self.assertTrue(pins.request(request))
        self.view.set_line(request)
        self.assertTrue(pins.route(self.view, request))
        self.assertFalse(self.view.line)
        return self.view.panel

    def finish(self, panel):
        self.addCleanup(panel.close)
        deadline = time.monotonic()+12
        while panel.next_tick is not None:
            self.assertLess(time.monotonic(), deadline)
            panel.refresh()
            if panel.next_tick is not None:
                time.sleep(.01)
        return panel.body

    def texts(self):
        for name, body in [('North.md', 'Transit costs 45 euros.'), ('South.txt', 'Transit costs 60 euros.')]:
            (self.downloads/name).write_text(body)
        v = self.view
        v.panel = tui.console_explorer.Explorer(v, [str(self.downloads)])
        v.panel.key(v, '\x01')
        self.assertTrue(pins.pin_selected(v))
        self.assertEqual(len(v.pins.items), 2, v.panel.note)
        v.panel.close()
        v.panel = None

    def test_real_offline_pdf_workflow_preserves_order_and_reviews_before_writing(self):
        v = self.view
        for index, word in enumerate(('Skip', 'Ocean', 'Harbor', 'River', 'secret')):
            path = self.downloads/(word+'.PDF')
            write_pdf(path, ('text', 'Survey results'), ('text', word+' habitat'))
            with path.open('ab') as f:
                f.write(b' '*index*50)
        (self.downloads/'linked.pdf').symlink_to(self.downloads/'River.PDF')
        panel = self.ask('Find the three largest PDFs in Downloads')
        self.assertEqual([p.row.label for p in v.pins.documents], ['River.PDF', 'Harbor.PDF', 'Ocean.PDF'])
        self.assertEqual(pins.hint(v), '3 pinned · /context')
        v.draw()
        v.key('\x1b')
        (self.downloads/'Late arrival.pdf').write_bytes(b'x'*4096)
        panel = self.ask('Compare their contents')
        result = self.finish(panel)
        self.assertIn('Shared terms', result)
        self.assertIn('River habitat', result)
        self.assertIn('Harbor habitat', result)
        self.assertNotRegex(result, 'Skip|Late arrival|secret')
        v.key('\x1b')
        summary = self.ask('Summarize the differences').body
        self.assertIn('Ocean habitat', summary)
        self.assertNotIn('distinct terms', summary)
        v.key('\x1b')
        panel = self.ask('Save that summary to my Documents folder')
        v.draw()
        v.screen.get_wch.side_effect = iter('[200~y\r\x1b[201~')
        self.assertTrue(v.read_paste())
        v.key('\n')
        v.key('\x1b')
        self.assertFalse(list(self.documents.iterdir()))
        panel = self.ask('Save that summary to Documents')
        v.key('y')
        self.assertEqual(panel.path.read_text(encoding='utf-8'), summary+'\n')
        self.assertEqual(panel.path.stat().st_mode & 0o777, 0o600)
        v.key('y')
        self.assertEqual(len(list(self.documents.iterdir())), 1)
        self.chat.assert_not_called()
        self.assertFalse(v.history or v.rows)

    def test_files_selection_revalidate_at_save_and_keep_both(self):
        self.texts()
        self.assertIn('45', self.finish(self.open('compare')))
        first = self.documents/'Document differences.txt'
        first.write_text('Original')
        panel = self.open('save')
        self.assertNotEqual(first, panel.path)
        panel.path.write_text('New arrival')
        self.view.key('y')
        self.assertEqual(panel.mode, 'error')
        self.assertEqual(panel.path.read_text(encoding='utf-8'), 'New arrival')
        panel = self.open('save')
        (self.downloads/'North.md').write_text('Changed')
        self.view.key('y')
        self.assertFalse(panel.path.exists())
        self.assertEqual(first.read_text(), 'Original')
        self.assertRaises(ValueError, self.open, 'summarize')

    def test_swapped_destination_and_changed_source_during_comparison(self):
        self.texts()
        panel = self.open('compare')
        panel.refresh()
        (self.downloads/'North.md').write_text('Replacement')
        self.finish(panel)
        self.assertEqual(panel.mode, 'error')
        self.assertIsNone(self.view.pins.report)
        self.texts()
        self.finish(self.open('compare'))
        panel = self.open('save')
        self.documents.rename(self.home/'original')
        self.documents.mkdir()
        self.view.key('y')
        self.assertFalse(panel.path.exists())
        self.assertFalse(list((self.home/'original').iterdir()))

    def test_missing_documents_creation_is_reviewed_and_does_not_follow_a_link(self):
        self.texts()
        self.finish(self.open('compare'))
        self.documents.rmdir()
        panel = self.open('save')
        self.assertIn('Create Documents', panel.body)
        self.assertFalse(self.documents.exists())
        self.documents.symlink_to(self.downloads)
        self.view.key('y')
        self.assertEqual(panel.mode, 'error')
        self.assertFalse(panel.path.exists())
        self.documents.unlink()
        panel = self.open('save')
        self.view.key('y')
        self.assertTrue(panel.path.is_file())
        self.assertEqual(self.documents.stat().st_mode & 0o777, 0o700)

    def test_mixed_context_rechecks_apps_windows_and_redacted_outcomes(self):
        v = self.view
        for topic in ('apps', 'windows'):
            v.dashboard = tui.Dashboard(topic, self.rpc)
            v.dashboard.refresh()
            if topic == 'apps':
                v.browser = tui.lists.Browser(v.dashboard.collection(), root=True)
                v.browser.key('\x01')
            self.assertTrue(pins.pin_selected(v))
            v.browser = v.dashboard = None
        self.assertEqual(len(v.pins.items), 3)
        v.output.begin('Private heading')
        v.output.rows.extend([('text', 'Survey done'), ('text', 'token=FAKE')])
        v.output.finish(['help'], {})
        v.panel = tui.console_transcript.Transcript(v, [], self.rpc)
        self.assertTrue(pins.pin_selected(v))
        self.assertEqual(len(v.pins.items), 4, v.panel.note)
        v.panel.close()
        panel = self.open('ask')
        action, draft = panel.key(v, '\n')
        self.assertEqual(action, 'chat')
        self.assertIn('Survey done', draft)
        self.assertIn('Window · Editor', draft)
        self.assertNotRegex(draft, 'FAKE|Personal|Private|Other')
        self.chat.assert_not_called()
        self.apps.reverse()
        self.open('ask')
        self.layout[0]['identity'] = 'other'
        self.assertRaises(ValueError, self.open, 'ask')
        self.layout[0]['identity'] = 'first'
        self.apps[0]['name'] = 'Renamed'
        self.assertRaises(ValueError, self.open, 'ask')
        self.apps[0]['name'] = 'Other'
        v.output.clear()
        self.assertRaises(ValueError, self.open, 'ask')

    def test_unsent_draft_bound_to_live_sources_and_cleared_on_sharing(self):
        self.texts()
        self.finish(self.open('compare'))
        v = self.view
        panel = self.open('ask')
        action, draft = panel.key(v, '\n')
        self.assertNotIn('North.md', draft)
        self.assertIn('Transit', draft)
        v.open_chat('new')
        v.chat.handoff = True
        panel.bind(v.chat)
        panel.close()
        v.panel = None
        v.set_line(draft)
        v.chat.preview(draft)
        self.assertEqual(v.chat.review[1][-1], draft)
        pins.validate_send(v)
        (self.downloads/'North.md').unlink()
        self.assertRaises(ValueError, pins.validate_send, v)
        self.assertIsNone(v.chat.review)
        self.assertFalse(any(call.args[0][1] == 'send' for call in self.chat.call_args_list))
        self.status['sharing'] = True
        self.assertRaises(ValueError, pins.validate_send, v)
        self.assertFalse(pins.hint(v) or v.line or v.chat)
        v.chat = object()
        v.set_line('Unrelated draft')
        pins.clear(v)
        self.assertEqual(v.line, 'Unrelated draft')

    def test_layout_protected_windows_and_find_selection(self):
        v = self.view
        v.panel = pins.Layout(v, [])
        self.assertTrue(pins.pin_selected(v))
        self.assertEqual(v.pins.items[0].identity[0], 'first')
        v.panel.close()
        v.panel = tui.Find(v, ['type:app', 'Editor'])
        self.assertTrue(pins.pin_selected(v))
        self.assertEqual([p.kind for p in v.pins.items], ['windows', 'open'])
        self.layout.clear()
        panel = self.open()
        self.assertIn('Unavailable', panel.browser.visible[0].label)
        self.assertRaises(ValueError, self.open, 'ask')

    def test_no_implicit_pin_or_partial_batch(self):
        v = self.view
        self.assertFalse(pins.pin_selected(v))
        for n in range(13):
            (self.downloads/f'{n}.txt').touch()
        v.panel = tui.console_explorer.Explorer(v, [str(self.downloads)])
        v.panel.key(v, '\x01')
        self.assertTrue(pins.pin_selected(v))
        self.assertIn('12', v.panel.note)
        self.assertFalse(pins.hint(v))

    def test_real_decoder_cancel_and_privacy_loss(self):
        for n in range(2):
            write_pdf(self.downloads/f'{n}.pdf', ('text', 'Sample'))
        self.ask('Find the 2 largest PDFs in Downloads')
        for blocked in (False, True):
            panel = self.open('compare')
            panel.refresh()
            reader = panel.reader
            if blocked:
                self.status['locked'] = True
                panel.refresh()
                self.assertFalse(pins.hint(self.view) or panel.samples or panel.context)
            else:
                self.view.key('\x1b')
                self.assertIsNone(self.view.panel)
            if reader:
                self.assertIsNotNone(reader.process.poll())
                self.assertTrue(reader.output.closed)

    def test_non_text_credentials_and_oversize_are_never_partial_success(self):
        for kind, text in (('blank', ''), ('text', 'password=Example123')):
            write_pdf(self.downloads/'A.pdf', (kind, text))
            write_pdf(self.downloads/'B.pdf', ('text', 'Ordinary text'))
            self.ask('Find the two largest PDFs in Downloads')
            panel = self.open('compare')
            self.finish(panel)
            self.assertEqual(panel.mode, 'error')
            self.assertFalse(self.view.pins.report or panel.samples)
            self.assertNotIn('Example123', panel.body)
        with (self.downloads/'A.pdf').open('wb') as f:
            f.truncate(16 * 1024 * 1024 + 1)
        self.ask('Find the two largest PDFs in Downloads')
        with patch('console_pins_docs.subprocess.Popen') as start:
            self.assertIn('16 MiB', self.finish(self.open('compare')))
            start.assert_not_called()

    def test_ranked_set_excludes_earlier_files_and_supports_compact_pointer_navigation(self):
        self.texts()
        for n in range(2):
            write_pdf(self.downloads/f'{n}.pdf', ('text', f'Test {n}'))
        panel = self.ask('Find the two largest PDFs in Downloads')
        self.assertEqual(len(self.view.pins.items), 4)
        self.assertEqual(len(self.view.pins.documents), 2)
        self.view.draw()
        with patch('curses.getmouse', return_value=(0, 3, 5, 0, curses.BUTTON3_CLICKED)):
            self.view.key(curses.KEY_MOUSE)
        self.assertTrue(panel.browser.stack)
        self.view.key('\x1b')
        self.view.key('\x1b')
        self.assertNotIn('Transit', self.finish(self.open('compare')))
        self.assertIsNotNone(self.view.pins.report)
        (self.downloads/'1.pdf').unlink()
        panel = self.open()
        self.assertIn('Unavailable', str(panel.browser.visible))
        self.assertNotIn('1.pdf', str(panel.browser.visible))

    def test_selection_filter_removal_and_last_result(self):
        self.texts()
        v = self.view
        panel = self.open()
        v.draw()
        for key in ('s', 'o', curses.KEY_RIGHT, curses.KEY_DOWN, '\n'):
            v.key(key)
        self.assertEqual([p.row.label for p in v.pins.items], ['North.md'])
        v.key('\x1b')
        v.panel = tui.Find(v, ['South'])
        v.key('\x1b')
        self.ask('Pin it')
        self.assertEqual([p.row.label for p in v.pins.items], ['North.md', 'South.txt'])
        self.open('clear')
        self.assertFalse(pins.hint(v))

    def test_invalid_data_stays_local(self):
        for raw in (b'password=example', b'\x1b[2J', b'a\x00b', b'   ', b'\xff'):
            self.assertRaises(ValueError, docs._sample, raw)
        for text in ('/compare foo', 'save that summary to /tmp', 'compare them and send',
                     'pin it\n/open Editor', 'open the second one'):
            self.assertFalse(pins.route(self.view, text))
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='example'):
            self.assertRaises(ValueError, self.open)
        self.chat.assert_not_called()


if __name__ == '__main__':
    unittest.main()
