# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the reply inspector against a disposable state directory and a fake Editor."""
import curses
import os
from pathlib import Path
import stat
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Palette
from console_results import Results, available
from console_rich import width


CODE = 'if True:\n\tprint("世界")\n'
TABLE = '| Day | Event |\n| --- | --- |\n| Mon | Standup |\n'
REPLY = '## Standup\nRead this.\n```python\n' + CODE + '```\n' + TABLE + '\nAll done.'


def state(text=REPLY, **fields):
    return dict(dict(id='t-123', revision='v1', last='m-3', mode='safe', running=False, problem='',
                     messages=[dict(role='assistant', text=text, chars=len(text))]), **fields)


class ReplyTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_STATE_HOME=str(self.root)))
        self.drafts = self.root/'lumenstep/drafts'
        self.rpc = Mock(return_value=state())
        self.viewer = Results(state(), self.rpc)
        self.view = SimpleNamespace(palette=Palette('mono'), screen=Mock())

    def draw(self, h=24, w=90):
        lines = []
        def put(y, x, text, style):
            self.assertTrue(0 <= y < h and 0 <= x < w-1)
            self.assertLessEqual(x + width(text), w-1, (y, x, text))
            lines.append((y, x, text, style))
        self.viewer.draw(self.view, put, h, w)
        y, x = self.view.screen.move.call_args.args
        self.assertTrue(0 <= y < h and 0 <= x < w)
        return lines

    def mouse(self, x, y, button=curses.BUTTON1_CLICKED):
        with patch('curses.getmouse', return_value=(0, x, y, 0, button)):
            self.viewer.key(curses.KEY_MOUSE)

    def test_broker_menu_and_shortcut_preserve_chat_draft(self):
        from assistant_broker import AssistantBroker
        from console_chat import Chat
        from console_tui import Console

        self.enterContext(patch.dict(os.environ, NO_COLOR='1', XDG_RUNTIME_DIR=str(self.root),
                                     LUMEN_ASSISTANT_TEST='1'))
        desktop = Mock()
        desktop.mcp.config.enabled = False
        broker = AssistantBroker(desktop, runtime_dir=self.root, out_dir=self.root, home_dir=self.root,
                                 pref_path=self.root/'prefs', threads_path=self.root/'threads', personal=True)
        self.addCleanup(broker.shutdown)
        thread = broker.threads[0]
        thread['messages'] = [dict(id='m-reply', role='assistant', text=REPLY)]
        dispatch = Mock(side_effect=lambda argv: broker.console_request(argv[1:]))
        self.enterContext(patch('console_chat.rpc', dispatch))
        self.enterContext(patch('console_tui.rpc', dispatch))
        self.enterContext(patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True)))
        screen = Mock()
        screen.getmaxyx.return_value = (22, 92)
        view = Console(screen)
        view.chat = Chat(thread['id'])
        view.set_line('Unsent question')
        view.pos = 4
        view.draw()
        view.key('\x0b')
        menu = view.chat.menu
        for name, _ in menu.items:
            if name == 'results':
                break
            view.key(curses.KEY_DOWN)
        view.key('\n')
        view.draw()
        self.assertIsInstance(view.results, Results)
        view.key('\x1b')
        self.assertIsNone(view.results)
        view.key('\x17')
        view.key('\t')
        view.key('e')
        view.draw()
        screen.get_wch.side_effect = iter('[200~y\n\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertTrue(view.results.review)
        thread['messages'][-1]['text'] = 'A changed reply'
        view.key('y')
        self.assertIn('changed', view.results.note)
        view.key('\x1b')
        self.assertIsNone(view.results)
        self.assertEqual((view.line, view.pos), ('Unsent question', 4))
        self.assertFalse(self.drafts.exists())
        self.assertTrue(all(c.args[0][0] == '_chat' for c in dispatch.call_args_list))

    def test_complete_current_safe_reply_only(self):
        for fields in [dict(running=True), dict(problem='No access'), dict(mode='full_access'),
                       dict(last=''), dict(messages=[])]:
            self.assertFalse(available(state(**fields)))
        for fields in [dict(failed=True), dict(copied=True), dict(role='user'),
                       dict(text='…abbreviated'), dict(text=' ', chars=1)]:
            candidate = state()
            candidate['messages'][-1].update(fields)
            with self.assertRaises(ValueError):
                Results(candidate, self.rpc)

    def test_blocks_keep_fence_body_and_table_markup(self):
        obj = self.viewer
        self.assertEqual([b.kind for b in obj.blocks], ['Text', 'Code', 'Table', 'Text'])
        self.assertEqual(obj.blocks[1].text, CODE)
        self.assertEqual(obj.blocks[2].text, TABLE)
        self.assertTrue(any('Reply results' in text for _, _, text, _ in self.draw()))
        self.mouse(5, 6)
        self.assertEqual(obj.index, 1)
        self.assertTrue(any(text == 'if' and role == 'title' for _, _, text, role in self.draw()))
        obj.key('\t')
        self.assertTrue(any('Standup' in text and '│' in text for _, _, text, _ in self.draw()))
        obj.key(curses.KEY_BTAB)
        self.draw(12, 24)
        self.mouse(19, 2)
        self.assertEqual(obj.index, 2)
        self.draw(12, 24)
        self.mouse(15, 2)
        self.assertEqual(obj.index, 1)
        self.assertEqual(obj.key('\x1b'), 'back')
        self.rpc.assert_not_called()

    def test_empty_unfinished_and_tilde_fences(self):
        for text in ['```py\nmissing closing fence', '```\n```']:
            self.assertEqual(Results(state(text), self.rpc).blocks[0].kind, 'Text')
        block, = Results(state('~~~~\n~~~\n~~~~'), self.rpc).blocks
        self.assertEqual((block.kind, block.text), ('Code', '~~~\n'))

    def test_search_across_blocks_and_cancel(self):
        obj = self.viewer
        obj.key('/')
        obj.paste('STANDUP')
        obj.key('\n')
        self.assertEqual(obj.matches, [(0, 0), (2, 2)])
        obj.key('n')
        self.assertEqual(obj.index, 2)
        self.assertTrue(any('Standup' in text and role == 'chosen' for _, _, text, role in self.draw()))
        obj.key('N')
        self.assertEqual(obj.index, 0)
        obj.key('/')
        obj.paste('new search')
        obj.key('\x1b')
        self.assertEqual(len(obj.matches), 2)
        obj.key('\x1b')
        self.assertFalse(obj.matches)
        obj.key('/')
        obj.paste('missing')
        obj.key('\n')
        self.assertIn('No matching', obj.note)
        self.rpc.assert_not_called()

    def test_long_wide_rows_compact_search_and_review(self):
        self.viewer = obj = Results(state('~~~py\n' + '世界'*48 + '\n' + 'line\n'*32 + 'end\n~~~'), self.rpc)
        self.draw(12, 24)
        obj.key(curses.KEY_NPAGE)
        self.draw(12, 24)
        self.assertEqual(obj.scroll, obj.page)
        self.mouse(4, 4, curses.BUTTON5_PRESSED)
        self.assertEqual(obj.scroll, obj.page+3)
        obj.key(curses.KEY_HOME)
        obj.key('/')
        obj.paste('世界'*50)
        self.draw(12, 24)
        obj.key('\x15')
        obj.paste('end')
        obj.key('\n')
        self.assertTrue(any(text == 'end' for _, _, text, _ in self.draw(12, 24)))
        top = obj.scroll
        obj.key('e')
        self.draw(12, 24)
        self.assertEqual(obj.scroll, 0)
        obj.key(curses.KEY_END)
        self.draw(12, 24)
        obj.key('\x1b')
        self.assertEqual(obj.scroll, top)

    def test_explicit_confirm_only_opens_private_plain_text(self):
        obj = self.viewer
        obj.key(curses.KEY_RIGHT)
        obj.key('\n')
        self.assertTrue(any('Open in Editor' in text for _, _, text, _ in self.draw()))
        obj.key('\t')
        obj.paste('y')
        obj.key('\n')
        obj.key('\x1b')
        obj.key('y')
        self.rpc.assert_not_called()
        self.assertFalse(self.drafts.exists())
        obj.key('e')
        obj.key('y')
        path, = self.drafts.iterdir()
        self.assertEqual(self.rpc.call_args_list, [call(['_chat', 't-123']), call(['edit', str(path)])])
        self.assertEqual(path.suffix, '.txt')
        self.assertEqual(path.read_text(), CODE)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.drafts.stat().st_mode), 0o700)
        self.assertIsNone(obj.review)

    def test_recheck_before_creating_file(self):
        for updated in [state(last='other'), state(id='other'), state(revision='v2'),
                        state(REPLY.replace('True', 'None')), state(mode='full_access'), state(running=True)]:
            rpc = Mock(return_value=updated)
            obj = Results(state(), rpc)
            obj.key('e')
            obj.key('y')
            self.assertIn('changed', obj.note)
            rpc.assert_called_once_with(['_chat', 't-123'])
            self.assertFalse(self.drafts.exists())

    def test_hidden_controls_and_symlink_are_rejected(self):
        obj = Results(state('hello\x1b[0m'), self.rpc)
        obj.key('e')
        self.assertIsNone(obj.review)
        self.rpc.assert_not_called()
        outside = self.root/'elsewhere'
        outside.mkdir(mode=0o700)
        self.drafts.parent.mkdir()
        self.drafts.symlink_to(outside)
        self.viewer.key('e')
        self.viewer.key('y')
        self.rpc.assert_called_once_with(['_chat', 't-123'])
        self.assertEqual(list(outside.iterdir()), [])

    def test_failed_editor_keeps_recoverable_draft(self):
        self.rpc.side_effect = [state(), RuntimeError('Cannot start Editor')]
        self.viewer.key('e')
        self.viewer.key('y')
        path, = self.drafts.iterdir()
        self.assertIn(str(path), self.viewer.note)
        self.assertEqual(path.read_text(), self.viewer.blocks[0].text)

    def test_diff_shares_highlighting_but_review_keeps_source(self):
        from console_rich import markdown
        patch_text = ('--- a/path\n+++ b/path\n@@ -1,2 +1,2 @@\n'
                      '-city = "London"\n-price = 132\n+city = "Paris"\n+price = 152\n+hello = "你好"\n')
        text = '~~~diff\n' + patch_text + '~~~'
        self.viewer = panel = Results(state(text), self.rpc)
        for cells in (18, 30, 90):
            rows = list(panel._rows(cells))
            self.assertEqual(rows, list(markdown(text, cells))[1:-1])
            self.assertTrue(all(width(line) <= cells for _, line in rows))
            self.assertEqual(''.join(line[4:] for _, line in rows), patch_text.replace('\n', ''))
        self.assertIn(('title', '--- a/path'), rows[0][0])
        self.assertIn(('accent', '@@ -1,2 +1,2 @@'), rows[2][0])
        self.assertIn(('error', 'London'), rows[3][0])
        self.assertIn(('error', '3'), rows[4][0])
        self.assertIn(('good', 'Paris'), rows[5][0])
        self.assertIn(('good', '5'), rows[6][0])
        self.assertIn(('good', '+hello = "你好"'), rows[7][0])
        self.draw(12, 24)
        panel.key('e')
        self.assertEqual([line for _, line in panel._rows(90)], patch_text.splitlines())
        panel.key('\x1b')
        self.rpc.assert_not_called()
