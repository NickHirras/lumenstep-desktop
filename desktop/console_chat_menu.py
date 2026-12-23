# SPDX-License-Identifier: GPL-2.0-or-later
"""Keyboard menus and scoped reviews within a shared Assistant conversation."""
import curses

import console_context
import console_tools
import console_results

ENTER = ('\n', '\r', curses.KEY_ENTER)
ESC = ('\x1b', '\x03')


class ChatMenu:
    """The active review freezes the choices. Each effect rechecks its source."""
    def __init__(self):
        self.index = 0

    def _pick(self, chat, title, kind, items):
        if not items:
            raise ValueError('No choices available. Refresh the conversation.')
        self.index = 0
        self.kind, self.items = kind, items
        chat.review = (title, ['_chat', 'menu'])

    def _actions(self, chat):
        s = chat.state
        items = [('context', 'Insert desktop context')]
        if console_tools.actions(s):
            items.insert(0, ('outcomes', 'Open a tool result'))
        if s.get('question'):
            items.insert(0, ('question', 'Answer the pending question'))
        if not s['running'] and s['messages'] and not s['problem']:
            items.append(('branches', 'Branch from a reply'))
        if s.get('parent'):
            items.append(('parent', 'Return to original conversation'))
        if any(m.get('tools') for m in s['messages']):
            items.append(('tools', 'Collapse tool details' if chat.expanded else 'Expand tool details'))
        if not s['running'] and not s['problem']:
            items.append(('file', 'Remove attachment' if chat.attachment else 'Attach a document or screenshot'))
        if console_results.available(s):
            items.append(('results', 'Browse reply results'))
        items.append(('open', 'Open in Assistant'))
        self._pick(chat, 'Chat actions', 'actions', items)

    def _question(self, chat):
        q = chat.state['question']
        items = [(str(i), text) for i, text in enumerate(q['options'])]
        items.append(('skip', 'Skip question'))
        self._pick(chat, 'Choose an answer', 'question', items)

    def _review(self, chat, label, lines, request):
        self.lines = lines
        chat.review = (label, ['_chat', 'confirm-menu', *request])

    def _respond(self, chat, kind, value):
        q = chat.state['question']
        if kind == 'custom':
            if not q['allow_custom']:
                raise ValueError('Choose an option with Ctrl+P. This question has fixed answers.')
            if not value.isprintable() or len(value) > 1000:
                raise ValueError('Use a single line of up to 1000 characters.')
        text = q['options'][int(value)] if kind == 'option' else value
        lines = [q['question'], '', text or 'Skip without sending an answer.']
        label = 'Skip question' if kind == 'skip' else 'Send answer'
        self._review(chat, label, lines, ['respond', chat.id, q['revision'], kind, value])

    def _switch(self, view, tid, draft=''):
        chat = view.chat
        chat.expanded = False
        chat.load(tid)
        view.set_line(draft)
        view.sessions.remember_thread(tid)

    def _choose(self, view, rpc):
        chat = view.chat
        key, label = self.items[self.index]
        rev = chat.state['revision']
        if self.kind == 'question':
            self._respond(chat, 'skip' if key == 'skip' else 'option', '' if key == 'skip' else key)
        elif self.kind == 'context':
            text = console_context.summary(key, rpc)
            view.insert_message(text)
        elif self.kind == 'starters':
            view.set_line(label)
        elif self.kind == 'outcomes':
            self._review(chat, 'Open result', [label], ['outcome', chat.id, rev, key])
        elif self.kind == 'branches':
            result = rpc(['_chat', 'branch-preview', chat.id, rev, key])
            lines = [result['title'], 'Safe Mode · New scratch folder · No inherited permissions',
                     'Review the editable draft below. Creating the branch sends nothing.', '',
                     *result['draft'].splitlines()]
            self._review(chat, 'Create branch', lines, ['branch', chat.id, rev, key, result['token']])
        elif key == 'context':
            self._pick(chat, 'Insert text from this desktop', key, [
                (word, word[9:].capitalize() + '  ·  ' + desc)
                for word, (_, desc) in console_context.CHOICES.items()])
        elif key == 'outcomes':
            self._pick(chat, 'Choose a tool result', key,
                       [(item['token'], item['label']) for item in console_tools.actions(chat.state)])
        elif key == 'question':
            self._question(chat)
        elif key in ('branches', 'parent'):
            if view.line or chat.attachment:
                raise ValueError('Finish or clear this draft before switching conversations.')
            if key == 'parent':
                self._switch(view, chat.state['parent'])
            else:
                data = rpc(['_chat', 'branches', chat.id, rev])
                self._pick(chat, 'Branch after a completed reply', key,
                           [(p['id'], p['label']) for p in data['points']])
        elif key == 'tools':
            chat.control('\x14')
        elif key == 'file':
            view.file_prompt()
        elif key == 'results':
            view.results = console_results.Results(chat.state, rpc)
        elif key == 'open':
            chat.open()

    def control(self, view, key, rpc):
        chat = view.chat
        if chat.review:
            action = chat.review[1][1]
            if action not in ('menu', 'confirm-menu'):
                return False
            if key in ESC:
                chat.review = None
            elif action == 'menu':
                if key in (curses.KEY_DOWN, curses.KEY_UP):
                    self.index = (self.index + (1 if key == curses.KEY_DOWN else -1)) % len(self.items)
                elif key in ENTER:
                    chat.review = None
                    self._choose(view, rpc)
            elif key == 'y':
                request = chat.review[1][2:]
                chat.review = None
                result = rpc(['_chat', *request])
                if request[0] == 'branch':
                    self._switch(view, result['id'], result['draft'])
                else:
                    if request[0] == 'respond' and request[-2] == 'custom':
                        view.set_line('')
                    chat.refresh()
            return True
        if key == '\x0b':
            chat.refresh()
            self._actions(chat)
        elif chat.state.get('question') and key == '\x10':
            self._question(chat)
        elif chat.state.get('question') and key in ENTER and not view.navigated:
            if view.line.strip():
                self._respond(chat, 'custom', view.line.strip())
            else:
                self._question(chat)
        elif key == '\t' and not view.line and (items := console_context.starters(chat.state)):
            self._pick(chat, 'Start a conversation', 'starters', items)
        else:
            return False
        return True

    def rows(self, chat):
        label, request = chat.review
        if request[1] == 'confirm-menu':
            yield 'warning', label
            for line in self.lines:
                yield 'text', line
            return
        yield 'title', f'{label}   {self.index+1} / {len(self.items)}'
        if self.kind == 'question':
            yield 'accent', chat.state['question']['question']
        yield 'text', ''
        start = max(0, min(self.index-2, len(self.items)-5))
        for i, (_, text) in enumerate(self.items[start:start+5], start):
            yield f'item-{i}', (' ❯ ' if self.index == i else '   ') + text
        yield 'text', ''
        if self.kind in ('starters', 'context'):
            yield 'muted', 'Insert into the draft for editing. Nothing is sent.'
        elif self.kind == 'question' and chat.state['question']['allow_custom']:
            yield 'muted', 'For a custom answer, press Esc and type in the prompt.'
