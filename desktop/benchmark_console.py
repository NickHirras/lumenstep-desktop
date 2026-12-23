# SPDX-License-Identifier: GPL-2.0-or-later
"""Measure Console.draw with synthetic chat and team data, no terminal or provider required."""
import os
from statistics import median
import tempfile
from time import perf_counter
from unittest.mock import patch

from console_chat import Chat
from console_compare import Compare
from console_tui import Console


class Screen:
    def getmaxyx(self):
        return 30, 120

    def discard(self, *args):
        pass

    erase = addstr = move = refresh = discard


def report(label, draw, advance):
    draw()
    samples = []
    for i in range(25):
        advance(i)
        start = perf_counter()
        draw()
        samples.append((perf_counter()-start)*1000)
    print(f'{label}: median {median(samples):.3f} ms per frame')


def run():
    status = dict(lines=['Sample'], dnd=False, personal=False)
    with patch('console_tui.execute', return_value=status):
        view = Console(Screen())
    # The broker limits the transcript to the latest 12 messages within 30 kB.
    paragraph = ('Plan the riverside walk with time for a break. ' * 4 + '\n'
                 '~~~python\nfor n in range(10):\n    print(n)\n~~~\n'
                 '|Stop|Time|\n|---|---:|\n|Bridge|10:30|\n')
    messages = []
    for i in range(6):
        answer = f'## Route {i}\n' + paragraph * 14
        messages.extend([dict(role='user', tools=[], text=f'Describe route {i}.'),
                         dict(role='assistant', tools=[], text=answer, chars=len(answer), provider='local',
                              model_label='Assistant', effort='', failed=False)])
    state = dict(id='example', title='Walking', provider='local', name='Local', label='Assistant',
                 effort='', mode='safe', location='Preview', mcp=False, folders=[], older=True,
                 messages=messages, running=True, approval='', status='Responding…', problem='')
    with patch('console_chat.rpc', return_value=state):
        view.chat = Chat('example')
    report('Long conversation, typing', view.draw, lambda i: view.set_line('Draft ' + str(i)))
    report('Long conversation, streaming', view.draw,
           lambda i: messages[-1].update(text=answer + str(i), chars=len(answer) + len(str(i))))

    view.chat = None
    options = [dict(name='Local', label=f'Model {i}') for i in range(3)]
    team = dict(refs=[[f't{i}', f'm{i}'] for i in range(3)],
                options=options, roles=['Designer', 'Critic', 'Verifier'])
    replies = [dict(state='Running', text=f'Route {i}\n' + paragraph * 5, running=True)
               for i in range(3)]
    view.compare = Compare('Plan a walk', lambda _: dict(replies=replies), kind='team', restored=team)
    report('Three active replies, selecting', view.draw, lambda i: setattr(view.compare, 'index', i % 3))

    def stream(i):
        for reply in replies:
            reply['text'] += str(i)
        view.compare.refresh()

    report('Three active replies, streaming', view.draw, stream)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as home:
        with patch.dict(os.environ, HOME=home, XDG_STATE_HOME=home, XDG_CONFIG_HOME=home, NO_COLOR='1'):
            run()
