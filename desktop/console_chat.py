# SPDX-License-Identifier: GPL-2.0-or-later
"""One shared Assistant conversation. This view never interprets messages as commands."""
import curses
import re
import time

from console_art import reduced_motion
from console_cli import execute, rpc


def model_line(provider, model, effort):
    return ' · '.join(str(v) for v in (provider, model, effort) if v)


def markdown(text):
    """Block-level presentation only. Links, code and tool calls remain inert text."""
    fence = ''
    for line in text.splitlines():
        stripped = line.lstrip()
        if fence:
            if stripped.rstrip() == fence:
                fence = ''
                yield 'muted', '  ╰─'
            else:
                yield 'accent', '  │ ' + line
        elif match := re.match(r'(`{3,}|~{3,})(.*)', stripped):
            fence = match[1]
            yield 'muted', '  ╭─ ' + (match[2].strip() or 'Code')
        elif match := re.match(r'#{1,6}\s+(.+)', stripped):
            yield 'title', match[1]
        elif stripped.startswith('> '):
            yield 'muted', '  ▏ ' + stripped[2:]
        elif re.match(r'[-*+]\s+', stripped):
            yield 'text', '  • ' + stripped[2:]
        elif len(stripped) > 4 and stripped.startswith('**') and stripped.endswith('**'):
            yield 'title', stripped[2:-2]
        else:
            yield 'text', line


class Chat:
    def __init__(self, target):
        self.review = None
        self.expanded = False
        self.note = ''
        self.load(target)

    def load(self, target=None):
        request = ['_chat', self.id if target is None else target]
        if self.expanded:
            request.insert(1, 'details')
        self.state = rpc(request)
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

    def _pick(self):
        s = self.state
        if not self.picked:
            self.options = self.catalog['agents']
            selected = s['provider']
        elif len(self.picked) == 1:
            agent = self.picked[0]
            self.options = agent['models']
            selected = s['model'] if agent['id'] == s['provider'] else agent['default']
        else:
            agent, model = self.picked
            if not model['efforts']:
                self._review_choice('')
                return
            self.options = [dict(id=e) for e in model['efforts']]
            selected = (s['effort'] if (agent['id'], model['id']) == (s['provider'], s['model'])
                        else model['default'])
        self.index = next((i for i, o in enumerate(self.options) if o['id'] == selected), 0)
        self.review = ('Choose ' + ('agent', 'model', 'effort')[len(self.picked)], ['_chat', 'picker'])

    def _review_choice(self, effort):
        agent, model = self.picked
        self.review = ('Apply to thread', ['_chat', 'choose', self.id, self.catalog['revision'],
                                           agent['id'], model['id'], effort])

    def control(self, key):
        if self.review:
            action = self.review[1][1]
            if action == 'picker':
                if key in (curses.KEY_UP, curses.KEY_DOWN):
                    self.index = (self.index + (1 if key == curses.KEY_DOWN else -1)) % len(self.options)
                elif key in ('\n', '\r', curses.KEY_ENTER):
                    choice = self.options[self.index]
                    if len(self.picked) == 2:
                        self._review_choice(choice['id'])
                    else:
                        self.picked.append(choice)
                        self._pick()
                elif key in ('\x1b', '\x03'):
                    self.review = None
                return True
            if action == 'answer' and key == 'n':
                self.review[1][-1] = 'deny'
                self.confirm()
                self.refresh()
                return True
            return False
        if key == '\x07':
            self.refresh()
            if self.state['running']:
                self.note = 'Choose an agent after this turn finishes.'
                return True
            self.catalog = rpc(['_chat', 'choices', self.id])
            if self.state['revision'] != self.catalog['threadRevision']:
                raise ValueError('Conversation changed. Refresh before choosing an agent.')
            self.picked = []
            self._pick()
        elif key == '\x10':
            s = self.state
            if not s['approval']:
                self.note = 'No pending permission request.'
                return True
            result = rpc(['_chat', 'permission', self.id, s['revision'], s['approval']])
            self.permission = result['request']
            self.review = ('Allow once', ['_chat', 'answer', self.id, result['revision'],
                                          s['approval'], 'allow_once'])
        elif key == '\x14':
            self.expanded = not self.expanded
            self.refresh()
        else:
            return False
        return True

    def review_prompt(self):
        label, request = self.review
        if request[1] == 'picker':
            return ' ↑↓  Move   Return  Select   Esc  Cancel'
        if request[1] == 'answer':
            return ' y  Allow once   n  Deny   Esc  Later'
        return ' y  ' + label + '     Esc  Cancel'

    def _review_rows(self):
        label, request = self.review
        action = request[1]
        if action == 'send':
            yield 'warning', 'Send to this conversation'
            yield 'text', request[-1]
            yield 'muted', ''
            yield 'muted', 'The provider receives your message in the context of this thread.'
        elif action == 'stop':
            yield 'warning', 'Stop the current turn? Completed actions stay in effect.'
        elif action == 'picker':
            yield 'title', f'{label}   {self.index+1} / {len(self.options)}'
            for item in self.picked:
                yield 'muted', item.get('name') or item['label']
            start = max(0, min(self.index-2, len(self.options)-5))
            for i, o in enumerate(self.options[start:start+5], start):
                name = o.get('name') or o.get('label') or o['id']
                yield ('chosen', ' ❯ ' + name) if i == self.index else ('text', '   ' + name)
        elif action == 'choose':
            agent, model = self.picked
            yield 'warning', 'Use for future messages in this conversation?'
            yield 'title', model_line(agent['name'], model['label'], request[-1])
            yield 'muted', model_line(agent['id'], model['id'], '')
            if self.state['provider'] != agent['id']:
                yield 'text', 'Switching agents starts a new provider session. Local history stays here.'
        elif action == 'answer':
            p = self.permission
            # Keep every cell visible even when a wide character would cross a wrap.
            name, title, detail = (v if v.isascii() else ascii(v)
                                   for v in (p['tool_name'], p['title'], p['detail']))
            yield 'warning', 'Permission requested   ·   ' + name
            yield 'title', title
            yield 'text', '│ ' + detail + ' │'
            yield 'muted', 'Applies to this request only. Esc leaves it pending.'

    def rows(self, *, motion=False):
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
            yield from self._review_rows()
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
                for line in m['text'].splitlines():
                    yield 'text', line
                continue
            provider = s['name'] if m['provider'] == s['provider'] else m['provider']
            yield 'title', model_line(provider, m['model_label'], m['effort']) or 'Assistant'
            for i, (label, state) in enumerate(m['tools']):
                marker = '▾' if self.expanded else '▸'
                yield 'muted', f'  {marker} {label}   {state}'
                if self.expanded and m['details'][i]:
                    for line in m['details'][i].splitlines():
                        yield 'muted', '    │ ' + line
            yield from markdown(m['text'])
            if m['failed']:
                yield 'error', 'Turn failed. Open Assistant with Ctrl+O for details.'
        if s['approval']:
            yield 'warning', 'Permission requested · Ctrl+P to review here · Ctrl+O for Assistant'
        elif s['running']:
            chars = s['messages'][-1]['chars'] if s['messages'] else 0
            status = s['status'] or 'Working…'
            # Reuse the active turn's existing poll. Idle and review states have no animation timer.
            icon = '●'
            if motion and self.next_tick and not reduced_motion():
                icon = '◐◓◑◒'[int(self.next_tick * 4) % 4]
            yield 'good', icon + '  ' + status + (f'   ·   {chars:,} characters' if chars else '')
        elif s['problem']:
            yield 'warning', s['problem']
        if self.note:
            yield 'error', self.note

    def hint(self):
        if self.review:
            action = self.review[1][1]
            if action == 'stop':
                return ' Esc  Keep running'
            if action == 'answer':
                return ' PgUp/PgDn  Review   Esc  Leave pending'
            if action in ('picker', 'choose'):
                return ' Esc  Keep current agent and model'
            return ' PgUp/PgDn  Review   Esc  Back to editing'
        tools = ' Ctrl+T  Tools  ' if any(m['tools'] for m in self.state['messages']) else ''
        if self.state['running']:
            return tools + ' Ctrl+X  Stop   Ctrl+O  Assistant   Esc  Leave running'
        return ' Return  Review  ' + tools + ' Ctrl+Y  Plan   Ctrl+G  Agent   Ctrl+O  Assistant   Ctrl+R  Refresh   Esc  Back'
