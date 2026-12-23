# SPDX-License-Identifier: GPL-2.0-or-later
"""One shared Assistant conversation. This view never interprets messages as commands."""
import time

from console_cli import execute, rpc


def model_line(provider, model, effort):
    return ' · '.join(str(v) for v in (provider, model, effort) if v)


class Chat:
    def __init__(self, target):
        self.review = None
        self.note = ''
        self.load(target)

    def load(self, target=None):
        self.state = rpc(['_chat', self.id if target is None else target])
        self.id = self.state['id']
        self.next_tick = time.monotonic() + .25 if self.state['running'] else None

    def refresh(self):
        self.load()
        self.note = ''

    def open(self):
        execute(['assistant', 'open', self.id])

    def preview(self, text, stop=False):
        previous = self.state
        self.refresh()
        s = self.state
        if stop:
            if not s['running'] or previous['last'] != s['last']:
                raise ValueError('That turn ended. Check the conversation.')
            self.review = ('Stop this turn', ['_chat', 'stop', self.id, s['last']])
        elif s['running']:
            raise ValueError('Wait for the current turn to finish.')
        elif s['problem']:
            raise ValueError(s['problem'])
        elif s['revision'] != previous['revision']:
            raise ValueError('Conversation updated. Check the new context before reviewing your message.')
        elif text.strip():
            self.review = ('Send message', ['_chat', 'send', self.id, s['revision'], text.strip()])

    def confirm(self):
        _, request = self.review
        self.review = None
        rpc(request)
        return request[1] == 'send'

    def rows(self):
        s = self.state
        title = model_line(s['name'], s['label'] or s['model'], s['effort'])
        mode = 'Safe Mode' if s['mode'] == 'safe' else 'Full Access'
        mcp = 'on' if s['mcp'] else 'off'
        yield 'title', f"{title}   ·   {s['location']}"
        yield 'muted', f"{mode}   ·   Desktop MCP {mcp}   ·   {self.id}"
        for folder in s['folders']:
            yield 'muted', 'Folder   ' + folder
        if self.review:
            yield 'warning', ''
            if self.review[1][1] == 'send':
                yield 'warning', 'Send to this conversation'
                yield 'text', self.review[1][-1]
                yield 'muted', ''
                yield 'muted', 'The provider receives your message in the context of this thread.'
            else:
                yield 'warning', 'Stop the current turn? Completed actions stay in effect.'
            return
        if s['older']:
            yield 'muted', 'Earlier messages in Assistant · Ctrl+O'
        if not s['messages']:
            yield 'text', ''
            yield 'accent', 'Start a conversation'
            yield 'text', 'Type a message below. Return opens a review before sending.'
        for m in s['messages']:
            yield 'text', ''
            if m['role'] == 'user':
                yield 'accent', 'You'
            else:
                provider = s['name'] if m['provider'] == s['provider'] else m['provider']
                yield 'title', model_line(provider, m['model_label'], m['effort']) or 'Assistant'
            for label, state in m['tools']:
                yield 'muted', f'  · {label}   {state}'
            for line in m['text'].splitlines():
                yield 'text', line
            if m['failed']:
                yield 'error', 'Turn failed. Open Assistant with Ctrl+O for details.'
        if s['approval']:
            yield 'warning', 'Permission requested · Ctrl+O to review in Assistant'
        elif s['running']:
            yield 'good', '●  ' + (s['status'] or 'Working…')
        elif s['problem']:
            yield 'warning', s['problem']
        if self.note:
            yield 'error', self.note

    def hint(self):
        if self.review:
            return ' PgUp/PgDn  Review   Esc  Back to editing' if self.review[1][1] == 'send' else ' Esc  Keep running'
        if self.state['running']:
            return ' Ctrl+O  Review in Assistant   Ctrl+X  Stop turn   Esc  Leave running'
        return ' Return  Review   Ctrl+O  Open in Assistant   Ctrl+R  Refresh   Esc  Back'
