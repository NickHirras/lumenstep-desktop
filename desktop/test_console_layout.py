# SPDX-License-Identifier: GPL-2.0-or-later
"""Rendering work scales with changed messages while live controls keep updating."""
import os
import textwrap
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Palette
from console_chat import Chat
from console_cli import clean
from console_compare import Compare
from console_rich import clip, markdown, width, wrap


class LayoutTests(unittest.TestCase):
    def test_plain_text_fast_path_matches_wrapping_and_sanitization(self):
        for text in ('', '  ', '    x', 'x  ', 'x - y', 'a\t\x1b\x7f ', '0123456789' * 4):
            for cells in (2, 5, 40):
                for preserve in (False, True):
                    expected = textwrap.wrap(clean(text), cells, replace_whitespace=False,
                                             drop_whitespace=not preserve) or ['']
                    self.assertEqual(list(wrap(text, cells, preserve)), expected)
        self.assertEqual(clip('abc', -1), '')
        self.assertEqual(clip('a星b', 2), 'a')
        self.assertEqual(width('a星e\u0301'), 4)

    def test_chat_reflows_only_changed_bodies_and_keeps_tools_live(self):
        def answer(text):
            return dict(text=text, role='assistant', provider='local', model_label='Example',
                        effort='', failed=False, chars=len(text))

        messages = [dict(role='user', text='# Walk'), answer('# Walk'), answer('A wide path 星' * 8)]
        state = dict(id='example', name='Local', provider='local', label='Example', effort='',
                     location='Preview', mode='safe', mcp=False, folders=[], older=True,
                     messages=messages, running=True, status='Working…', approval='', problem='')
        with patch('console_chat.rpc', return_value=state):
            chat = Chat('example')
        with patch('console_chat.markdown', wraps=markdown) as render:
            rows = list(chat.rows(cells=50))
            self.assertIn(((('text', '# Walk'),), '# Walk'), rows)
            self.assertIn(((('title', 'Walk'),), 'Walk'), rows)
            self.assertEqual(render.call_count, 2)
            messages[-1]['tools'] = [('Read', 'done')]
            self.assertIn('Done', ''.join(line for _, line in chat.rows(cells=50)))
            self.assertEqual(render.call_count, 2)
            messages[-1]['text'] = 'Fresh'
            rows = list(chat.rows(cells=50))
            self.assertEqual(render.call_count, 3)
            self.assertIn('Fresh', [line for _, line in rows])
            self.assertFalse(any('path' in line for _, line in rows))
            self.assertEqual(len(chat._bodies), 3)
            del messages[0]
            list(chat.rows(cells=18))
            self.assertEqual(render.call_count, 5)
            self.assertEqual(len(chat._bodies), 2)
            chat.review = ('Send', ['_chat', 'send', 'example', 'revision', '  Review me  '])
            rows = list(chat.rows(cells=18))
            self.assertIn(('text', '  Review me  '), rows)
            self.assertFalse(any('Fresh' in line for _, line in rows))

    def test_team_reflows_changed_columns_and_drops_hidden_replies(self):
        data = dict(options=[dict(label=f'Model {n}', name='Sample') for n in range(3)],
                    roles=['Designer', 'Critic', 'Verifier'], refs=[['a', '1'], ['b', '2'], ['c', '3']])
        replies = [dict(text=f'Trail {n}', state='Running', running=True) for n in range(3)]
        panel = Compare('Plan', lambda _: dict(replies=replies), kind='team', restored=data)
        with patch.dict(os.environ, NO_COLOR='1'):
            view = Mock(palette=Palette())

        def draw(cells=120):
            output = []
            panel.draw(view, lambda y, x, text, style: output.append(text), 30, cells)
            return ' '.join(output)

        with patch('console_compare.wrap', wraps=wrap) as render:
            draw()
            self.assertEqual(render.call_count, 3)
            replies[1].update(state='Completed', running=False)
            panel.refresh()
            self.assertIn('Completed', draw())
            self.assertEqual(render.call_count, 3)
            replies[2]['more'] = True
            replies[0]['text'] = 'Changed'
            panel.refresh()
            result = draw()
            self.assertIn('Changed', result)
            self.assertIn('Open for more', result)
            self.assertEqual(render.call_count, 5)
            self.assertNotIn('Trail 1', draw(48))
            self.assertEqual(render.call_count, 6)
            self.assertEqual(len(panel._columns), 1)
            panel.replies = []
            self.assertNotIn('Changed', draw(48))
            self.assertFalse(panel._columns)
