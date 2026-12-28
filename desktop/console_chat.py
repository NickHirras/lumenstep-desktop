# SPDX-License-Identifier: GPL-2.0-or-later
"""One shared Assistant conversation. This view never interprets messages as commands."""
import curses
from console_lists import Collection, Item
import time

from console_art import reduced_motion
from console_chat_menu import ChatMenu
from console_cli import execute, rpc
import console_context
import console_attachments
import console_image_view
import console_tools
import console_results
from console_rich import markdown, wrap


def model_line(provider, model, effort):
    return ' · '.join(str(v) for v in (provider, model, effort) if v)


def _body(text, user, cells):
    """Message bodies are static between streamed updates, unlike tool state and labels."""
    source = (('text', line) for line in text.splitlines()) if user else markdown(text, cells)
    for style, line in source:
        if cells is None or isinstance(style, tuple):
            yield style, line
        else:
            # Like fenced code, mark these rows as already wrapped for Console.draw.
            for part in wrap(line, cells):
                yield ((style, part),), part


class Chat:
    def __init__(self, target, preferred=()):
        self._bodies = {}
        self.image_mode = False
        self.planning = False
        self.plan_review = False
        self.attachment = None
        self.path_draft = None
        self.menu = ChatMenu()
        self.review = None
        self.expanded = False
        self.note = ''
        self.load(target, preferred)

    def load(self, target=None, preferred=()):
        request = ['_chat', self.id if target is None else target]
        if target == 'new':
            request.extend(preferred)
        if self.expanded:
            request.insert(1, 'details')
        self.state = rpc(request)
        self.id = self.state['id']
        self.next_tick = time.monotonic() + .25 if self.state['running'] else None

    def refresh(self):
        # Stop polling on a failed refresh, but keep streaming through input errors.
        self.next_tick = None
        self.load()
        self.note = ''

    def open(self):
        execute(['assistant', 'open', self.id])

    def preview(self, text, stop=False, *, plan=False):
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
            if plan and (s['mode'] != 'safe' or self.attachment):
                raise ValueError('Use a Safe Mode conversation without attachments for a desktop plan.')
            self.plan_review = plan
            label = 'Send plan request to ' + s['name'] if plan else 'Send message'
            if self.attachment and self.attachment['kind'] == 'image':
                if not s.get('vision'):
                    raise ValueError('Choose an image-capable agent or remove the attachment.')
                label = 'Send image to ' + s['name']
            self.review = (label, ['_chat', 'send', self.id, s['revision'], text.strip()])

    def confirm(self):
        _, request = self.review
        self.review = None
        options = {}
        if request[1] == 'send' and self.attachment:
            payload = console_attachments.confirm(self.attachment, request[-1])
            if self.attachment['kind'] == 'image':
                request = ['_chat', 'send-image', *request[2:]]
                options['image'] = payload
            else:
                request = [*request, payload]
        rpc(request, **options)
        if request[1] in ('send', 'send-image'):
            self.attachment = None
            return True
        return False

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

    def collection(self):
        if self.review[1][1] == 'menu':
            rows = [Item(i, text) for i, (_, text) in enumerate(self.menu.items)]
            owner = self.menu
        else:
            rows = [Item(o['id'], o.get('name') or o.get('label') or o['id']) for o in self.options]
            owner = self
        return Collection(self.review[0], rows, owner.index, lambda i: [('Choose', '\n')],
                          select=lambda i: setattr(owner, 'index', i))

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
        if request[1] in ('picker', 'menu'):
            return ' ↑↓  Move   Return  Select   Esc  Cancel'
        if request[1] == 'answer':
            return ' y  Allow once   n  Deny   Esc  Later'
        return ' y  ' + label + '     Esc  Cancel'

    def _review_rows(self, cells=None):
        label, request = self.review
        action = request[1]
        if action in ('menu', 'confirm-menu'):
            yield from self.menu.rows(self)
        elif action == 'send':
            if item := self.attachment:
                yield 'accent', f"{item['title']}   ·   {item['name']}   ·   {item['size']:,} bytes"
                if item['kind'] == 'image':
                    rows = item['preview']
                    if cells and sum(len(text) for _, text in rows[0]) > cells:
                        rows = console_image_view.thumbnail(item['pixels'], cells)
                    for row in rows:
                        yield row, ''
                    if self.state.get('provider') == 'local':
                        yield 'muted', 'On this device only. The model receives a picture up to 1,024 pixels across.'
                    else:
                        yield 'warning', 'The provider receives the picture and may retain it. File metadata is removed.'
                elif item['kind'] == 'ocr':
                    yield 'muted', 'Check for recognition errors. Only the text below will be attached.'
                else:
                    yield 'muted', 'Only the following text is attached. Check it before sending.'
                for line in item.get('text', '').splitlines():
                    yield 'text', '│ ' + line
                yield 'muted', 'End of attachment'
            yield 'warning', 'Send to this conversation'
            for line in request[-1].split('\n'):
                yield 'text', line
            yield 'muted', ''
            if self.plan_review:
                yield 'muted', 'After the reply, press Ctrl+Y with an empty prompt to inspect the plan.'
            else:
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
                yield f'item-{i}', (' ❯ ' if i == self.index else '   ') + name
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
            name, title, *lines = (v if v.isascii() else ascii(v)
                                   for v in (p['tool_name'].split(' ')[0], p['title'], *p['detail'].split('\n')))
            yield 'warning', 'Permission requested   ·   ' + name
            yield 'title', title
            for line in lines:
                yield 'text', '│ ' + line + ' │'
            yield 'muted', 'Applies to this request only. Esc leaves it pending.'

    def rows(self, *, motion=False, cells=None):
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
            yield from self._review_rows(cells)
            return
        if s['older']:
            yield 'muted', 'Earlier messages in Assistant · Ctrl+O'
        if not s['messages']:
            yield 'text', ''
            yield 'accent', 'Start a conversation'
            yield 'text', 'Type a message below. Return opens a review before sending.'
            if prompts := console_context.starters(s):
                yield 'text', ''
                yield 'title', 'Ideas for this desktop    ·    Tab to choose'
                for prompt, _ in prompts:
                    yield 'text', '  ›  ' + prompt
                yield 'text', ''
                yield 'muted', 'Use @context: to add a desktop summary to your draft.'
        # Keep at most the current broker window (12 messages), at one width.
        previous, self._bodies = self._bodies, {}
        for m in s['messages']:
            yield 'text', ''
            user = m['role'] == 'user'
            if user:
                label = 'Attached image' if m.get('image') else 'Attached text'
                yield 'accent', 'You   ·   ' + label if m.get('attached') else 'You'
            else:
                provider = s['name'] if m['provider'] == s['provider'] else m['provider']
                yield 'title', model_line(provider, m['model_label'], m['effort']) or 'Assistant'
                yield from console_tools.rows(m, self.expanded, cells, motion and s['running'])
            key = (m['text'], user, cells)
            body = previous.get(key)
            if body is None:
                body = tuple(_body(*key))
            self._bodies[key] = body
            yield from body
            if not user and m['failed']:
                yield 'error', 'Turn failed. Open Assistant with Ctrl+O for details.'
        if q := s.get('question'):
            yield 'text', ''
            yield 'warning', 'Needs an answer    ·    Ctrl+P to choose'
            yield 'title', q['question']
            for i, option in enumerate(q['options'], 1):
                yield 'text', f'  {i}   {option}'
            if q['allow_custom']:
                yield 'muted', 'Or type an answer and press Return to review.'
        elif s.get('question_blocked'):
            yield 'warning', 'Open Assistant with Ctrl+O to answer the pending question.'
        elif s['approval']:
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
        if self.path_draft is not None:
            yield 'title', 'Attach a document or screenshot'
            if self.image_mode:
                yield 'warning', 'Image mode · Review a PNG or JPEG before sharing the picture.'
                yield 'muted', 'Tab switches back to local text recognition.'
            else:
                yield 'text', 'Type or drop one file path. Return reads the text locally.'
                yield 'muted', 'UTF-8 text up to 8 KiB   ·   PNG or JPEG via text recognition'
                if self.state.get('vision'):
                    yield 'accent', 'Tab switches to image mode to share the picture.'
        elif self.attachment:
            item = self.attachment
            size = f"{item['size']:,} bytes" if item['kind'] == 'image' else f"{len(item['text']):,} characters"
            yield 'accent', f"+ {item['name']}   ·   {item['title']}   ·   {size}"
            yield 'muted', 'Return reviews the attachment with your message. Ctrl+V removes it.'
        if self.note:
            yield 'error', self.note

    def hint(self):
        if self.path_draft is not None:
            return ' Return  Read locally   Esc  Back to message'
        if self.review:
            action = self.review[1][1]
            if action == 'send' and self.attachment and self.attachment['kind'] == 'image':
                return ' i  Image preview   PgUp/PgDn  Review   Esc  Back to editing'
            if action == 'menu':
                return ' ↑↓ select   Return choose   Esc dismiss   PgUp/PgDn scroll'
            if action == 'confirm-menu':
                return ' PgUp/PgDn review   Esc cancel'
            if action == 'stop':
                return ' Esc  Keep running'
            if action == 'answer':
                return ' PgUp/PgDn  Review   Esc  Leave pending'
            if action in ('picker', 'choose'):
                return ' Esc  Keep current agent and model'
            return ' PgUp/PgDn  Review   Esc  Back to editing'
        if self.state.get('question'):
            return ' Ctrl+P  Answer or skip   Ctrl+X  Stop   Ctrl+O  Assistant   Esc  Leave running'
        tools = ' Ctrl+T  Tools  ' if any(m['tools'] for m in self.state['messages']) else ''
        tools += ' Ctrl+K  Results  ' if console_tools.actions(self.state) else ' Ctrl+K  Actions  '
        if self.state['running']:
            return tools + ' Ctrl+X  Stop   Ctrl+O  Assistant   Esc  Leave running'
        last = self.state['messages'][-1] if self.state['messages'] else {}
        if (self.planning and last.get('role') == 'assistant'
                and last.get('text', '').lstrip().startswith('```lumen')):
            return ' Ctrl+Y  Inspect plan   Return  Review message  ' + tools + ' Esc  Back'
        if console_results.available(self.state):
            tools += ' Ctrl+W  Browse  '
        return ' Return  Review  ' + tools + ' Ctrl+V  File   Ctrl+Y  Plan   Ctrl+G  Agent   Ctrl+O  Assistant   Ctrl+R  Refresh   Esc  Back'
