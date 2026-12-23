# SPDX-License-Identifier: GPL-2.0-or-later
"""Review one question for two or three independent Safe Mode conversations."""
import curses
import hashlib
import json
import secrets
import time

from console_library import _state, _TONES
from console_rich import clip, width, wrap

_CHANGED = 'Comparison changed. Choose the models again.'
_ERRORS = (ValueError, RuntimeError, OSError)
_ENTER = ('\n', '\r', curses.KEY_ENTER)
_BACK = ('\x1b', '\x03', '\x04')


def _digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def _catalog(broker):
    from assistant_drivers import test_mode_enabled

    catalog = broker._console_choices_locked()
    mcp = getattr(broker.desktop, 'mcp', None)
    options = []
    seen = set()
    # Put each agent's default first so the first screen covers several providers.
    for agent in catalog['agents']:
        for model in agent['models']:
            pid, mid = agent['id'], model['id']
            resolved, label, effort = broker._resolve_model_and_effort_locked(pid, mid)
            if (not mid or resolved != mid or (pid, mid) in seen
                    or not all(v.isprintable() for v in (pid, mid, agent['name'], label, effort))):
                continue
            seen.add((pid, mid))
            options.append(dict(provider=pid, model=mid, effort=effort, name=agent['name'],
                                label=label, default=mid == agent['default']))
    if len(options) < 2:
        raise ValueError('Connect at least two models in System Settings → Actions & AI.')
    options.sort(key=lambda o: not o['default'])
    data = dict(options=options, mcp=bool(mcp and mcp.config.enabled),
                location='On this device · test agents' if test_mode_enabled() else 'Online')
    return dict(data, revision=_digest([catalog['revision'], data]))


def _check_question(question):
    if (not question or question != question.strip() or len(question) > 4096
            or not question.replace('\n', ' ').isprintable()):
        raise ValueError('Use /compare with a question of up to 4096 printable characters.')


def _selected(broker, catalog, question, indexes):
    _check_question(question)
    if len(indexes) not in (2, 3):
        raise ValueError('Choose two or three models.')
    if broker.personal and len(broker.threads) + len(indexes) > 40:
        raise ValueError('Close unused conversations in Assistant to make room for this comparison.')
    options = {str(i): row for i, row in enumerate(catalog['options'])}
    if any(i not in options for i in indexes):
        raise ValueError(_CHANGED)
    if len(set(indexes)) != len(indexes):
        raise ValueError('Choose distinct models.')
    return [options[i] for i in indexes]


def _start(broker, selected, question, mcp):
    # The shared turn pool runs these concurrently. A failed submission never
    # causes earlier destinations to be retried or the rest to start silently.
    refs = []
    for row in selected:
        thread = None
        try:
            if broker.lock_path.exists() or broker._stopped:
                raise RuntimeError
            initial = dict(model=row['model'], model_label=row['label'], effort=row['effort'])
            thread = broker._create_thread_locked(scratch=True, provider=row['provider'], initial=initial)
            scope = broker._console_scope_locked(thread)
            if (scope['problem'] or scope['mcp'] != mcp or scope['folders'] != [thread['cwd']]
                    or thread['remote_session_id'] or thread['messages'] or thread['attached_folders']
                    or any(scope[k] != row[k] for k in ('provider', 'model', 'effort'))):
                raise ValueError(_CHANGED)
            broker.send_prompt(thread['id'], question, console_revision=scope['revision'])
            refs.append([thread['id'], thread['messages'][-1]['id']])
        except _ERRORS:
            if thread and not thread['messages']:
                broker.threads.remove(thread)
                broker._save_threads_locked()
            return dict(refs=refs, error='Submission interrupted. Check /agents before sending again.')
    return dict(refs=refs)


def _reply(broker, tid, mid):
    thread = broker._find_thread_locked(tid)
    if thread and thread['id'] == tid and thread.get('mode') == 'safe':
        messages = thread['messages']
        # Even after opening the conversation and asking a follow-up, compare
        # the original answer rather than accidentally displaying a later turn.
        if len(messages) >= 2 and messages[1].get('id') == mid and messages[1]['role'] == 'assistant':
            reply = messages[1]
            state = _state(broker, thread if len(messages) == 2 else dict(running=False, messages=[reply]))
            text = reply.get('text') or ''
            # Worst case: three responses escaped as UTF-16 surrogate pairs.
            return dict(state=state, text=text[:1500], more=len(text) > 1500,
                        running=len(messages) == 2 and thread['running'])
    return dict(state='Unavailable', text='', running=False)


def request(broker, args):
    """One-use approval bound to exact prompt, targets, provider catalog and MCP state."""
    with broker._lock:
        if broker.lock_path.exists():
            raise RuntimeError('Session is locked.')
        notifications = getattr(broker.desktop, 'notifications', None)
        if notifications and notifications.private():
            raise ValueError('Comparisons are hidden while sharing.')
        if args == ['compare', 'choices']:
            return _catalog(broker)
        if args[:2] == ['compare', 'results'] and len(args) in (4, 6, 8):
            return dict(replies=[_reply(broker, tid, mid) for tid, mid in zip(args[2::2], args[3::2])])
        if len(args) < 4 or args[0] != 'compare' or args[1] not in ('review', 'send'):
            raise ValueError('Invalid comparison request.')
        _, action, token, question, *indexes = args
        reviews = vars(broker).setdefault('_comparison_reviews', {})
        approved = reviews.pop(token, None) if action == 'send' else None
        catalog = _catalog(broker)
        selected = _selected(broker, catalog, question, indexes)
        fingerprint = _digest([catalog['revision'], indexes, question])
        if action == 'review':
            if token != catalog['revision']:
                raise ValueError(_CHANGED)
            # Do not retain a copy of unsent prompts in the desktop broker.
            if len(reviews) >= 32:
                reviews.pop(next(iter(reviews)))
            nonce = secrets.token_hex(16)
            reviews[nonce] = (fingerprint, time.monotonic() + 300)
            return dict(token=nonce)
        if not approved or approved[0] != fingerprint or approved[1] <= time.monotonic():
            raise ValueError(_CHANGED)
        return _start(broker, selected, question, catalog['mcp'])


def _label(option):
    return ' · '.join(filter(None, (option['name'], option['label'], option['effort'])))


class Compare:
    """Selection and approval are separate. No key can repeat a submission."""
    def __init__(self, question, rpc):
        self.question = question.strip()
        _check_question(self.question)
        self.rpc = rpc
        self.catalog = rpc(['_chat', 'compare', 'choices'])
        self.phase, self.note = 'choose', ''
        self.index = self.scroll = 0
        self.next_tick = None
        self.page = 1
        self.picks = []
        self.targets = []

    def refresh(self):
        self.next_tick = None
        if self.phase != 'results' or not self.refs:
            return
        try:
            refs = [v for pair in self.refs for v in pair]
            self.replies = self.rpc(['_chat', 'compare', 'results', *refs])['replies']
            if any(row['running'] for row in self.replies):
                self.next_tick = time.monotonic() + .5
            self.note = self.problem
        except _ERRORS as exc:
            self.replies = []
            self.note = str(exc)

    def _send(self):
        # Switch state before RPC. A lost acknowledgement is not evidence that
        # the request failed and must not leave the review open for another y.
        self.phase = 'results'
        self.index = self.scroll = 0
        self.refs, self.replies = [], []
        try:
            result = self.rpc(['_chat', 'compare', 'send', self.token, *self.frozen])
            self.refs = result['refs']
            self.problem = result.get('error', '')
        except _ERRORS as exc:
            self.problem = f'{exc} Check /agents before sending again.'
        self.note = self.problem
        self.refresh()

    def key(self, key):
        if key == curses.KEY_MOUSE:
            _, x, y, _, button = curses.getmouse()
            if button & curses.BUTTON4_PRESSED:
                key = curses.KEY_UP if self.phase == 'choose' else curses.KEY_PPAGE
            elif button & curses.BUTTON5_PRESSED:
                key = curses.KEY_DOWN if self.phase == 'choose' else curses.KEY_NPAGE
            elif button & curses.BUTTON1_CLICKED:
                for left, top, right, bottom, index in self.targets:
                    if left <= x < right and top <= y < bottom:
                        self.index = index
                        if self.phase == 'results':
                            self.scroll = 0
                        break
            return None if key == curses.KEY_MOUSE else self.key(key)
        if key in _BACK:
            if self.phase == 'review':
                self.phase, self.scroll = 'choose', 0
                return
            return 'back'
        if key in (curses.KEY_NPAGE, curses.KEY_PPAGE):
            self.scroll = max(0, self.scroll + (self.page if key == curses.KEY_NPAGE else -self.page))
            if self.phase == 'choose':
                self.index = min(len(self.catalog['options'])-1, self.scroll)
            return
        if self.phase == 'review':
            if key == 'y':
                self._send()
            return
        if self.phase == 'results':
            if key == '\x12':
                self.refresh()
            elif key in _ENTER and self.replies and self.index < len(self.refs):
                if self.replies[self.index]['state'] != 'Unavailable':
                    return self.refs[self.index][0]
            count = len(self.picks)
        else:
            self.note = ''
            count = len(self.catalog['options'])
            if key == '\x12':
                try:
                    self.catalog = self.rpc(['_chat', 'compare', 'choices'])
                    self.picks.clear()
                    self.index = self.scroll = 0
                except _ERRORS as exc:
                    self.note = str(exc)
                return
            if key == ' ':
                if self.index in self.picks:
                    self.picks.remove(self.index)
                elif len(self.picks) == 3:
                    self.note = 'Choose at most three models.'
                else:
                    self.picks.append(self.index)
            elif key in _ENTER:
                self.frozen = [self.question, *map(str, self.picks)]
                try:
                    result = self.rpc(['_chat', 'compare', 'review', self.catalog['revision'], *self.frozen])
                except _ERRORS as exc:
                    self.note = str(exc)
                    return
                self.token = result['token']
                self.phase, self.scroll = 'review', 0
                return
        if key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_LEFT, curses.KEY_RIGHT):
            self.index = (self.index + (1 if key in (curses.KEY_DOWN, curses.KEY_RIGHT) else -1)) % count
            if self.phase == 'results':
                self.scroll = 0

    def _review(self):
        for index in self.picks:
            o = self.catalog['options'][index]
            yield 'title', _label(o)
            yield 'muted', o['provider'] + ' / ' + o['model']
        yield 'text', ''
        yield 'warning', f"Safe Mode   ·   {self.catalog['location']}   ·   Desktop MCP " + (
            'on' if self.catalog['mcp'] else 'off')
        yield 'text', 'Each model gets a new chat and scratch folder. Each request may use your quota.'
        yield 'text', ''
        yield 'accent', 'Question'
        for line in self.question.split('\n'):
            yield 'text', line

    def draw(self, view, put, h, w, age=None):
        palette = view.palette
        title = {'choose': 'Choose models', 'review': 'Review comparison', 'results': 'Compare replies'}[self.phase]
        put(0, 2, ('lumen  /  ' if w >= 34 else '') + title, 'title')
        if w >= 34:
            for i, letter in enumerate('lumen'):
                put(0, 2+i, letter, palette.ink(i/4))
        if w >= 42 and self.next_tick:
            put(0, w-9, '● Live', 'good')
        put(1, 1, '─'*(w-3), 'rule')
        self.targets = []
        options = self.catalog['options']
        self.page = h-7
        if self.phase == 'choose':
            put(2, 2, f'{len(self.picks)} selected · Pick 2–3', 'accent')
            put(3, 2, clip(self.question, w-5), 'muted')
            self.scroll = max(0, self.index+1-self.page, min(self.index, self.scroll, len(options)-self.page))
            for y, i in enumerate(range(self.scroll, min(len(options), self.scroll+self.page)), 4):
                selected = i == self.index
                label = _label(options[i]) if w >= 40 else options[i]['label']
                row = ('❯ ' if selected else '  ') + ('[x] ' if i in self.picks else '[ ] ') + label
                text = clip(row, w-5)
                tone = palette.selection(0) if selected else 'good' if i in self.picks else 'text'
                put(y, 2, text + ' '*(w-5-width(text)), tone)
                self.targets.append((2, y, w-2, y+1, i))
            controls = 'Space Mark   Enter Review   ↑↓ Move   Esc Back'
            hint = 'Ctrl+R Refresh   ·   Review before sending'
            if w < 51:
                controls, hint = 'Space Mark  Enter Go', '↑↓ Move    Esc Back'
        elif self.phase == 'review':
            rows = [(role, part) for role, line in self._review() for part in wrap(line, w-5, True)]
            self.page = h-6
            self.scroll = min(self.scroll, max(0, len(rows)-self.page))
            for y, (role, text) in enumerate(rows[self.scroll:self.scroll+self.page], 3):
                put(y, 2, text, role)
            controls = f'y  Send to {len(self.picks)} models   Esc  Edit selection'
            hint = 'PgUp/PgDn  Review the question and destinations'
            if w < 51:
                controls, hint = 'y Send    Esc Back', 'PgUp/PgDn Review'
            if len(rows) > self.page:
                put(2, 2, f'{self.scroll+1}–{self.scroll+self.page} of {len(rows)}', 'muted')
        else:
            self._results(put, h, w, options, palette)
            controls = '↑↓ Select   Enter Open   PgUp/PgDn Scroll   Esc Back'
            hint = 'Ctrl+R Refresh   ·   Leaving keeps turns running in /agents'
            if w < 63:
                controls, hint = '↑↓ Pick   Enter Open', 'PgUp/PgDn   Esc Back'
        review = self.phase == 'review'
        palette.rail(put, h-3, w, age, review)
        put(h-2, 2, controls, 'warning' if review else 'accent')
        put(h-1, 2, self.note or hint, 'warning' if self.note else 'muted')
        view.screen.move(h-2, 1)
        view.screen.refresh()

    def _results(self, put, h, w, options, palette):
        put(2, 2, clip(self.question, w-5), 'muted')
        self.page = h-9
        n = len(self.picks)
        columns = n if w >= 35*n else 1
        span = (w-2)//columns
        longest = 0
        for col in range(columns):
            i = col if columns > 1 else self.index
            option = options[self.picks[i]]
            x = 2+span*col
            cells = span-3
            self.targets.append((x, 4, x+cells, h-3, i))
            if col:
                for y in range(4, h-3):
                    put(y, x-2, '│', 'rule')
            label = _label(option) if cells >= 32 else option['label']
            name = ('❯ ' if self.index == i else '  ') + f'{i+1}/{n} ' + label
            text = clip(name, cells)
            put(4, x, text + ' '*(cells-width(text)), palette.selection(0) if self.index == i else 'title')
            row = self.replies[i] if i < len(self.replies) else None
            state = row['state'] if row else 'Not started' if i > len(self.refs) else 'Check /agents'
            put(5, x, clip(state, cells), _TONES.get(state, 'warning'))
            if not row:
                continue
            lines = [part for line in row['text'].splitlines() for part in wrap(line, cells, True)]
            if row.get('more'):
                lines.append('… Open for more')
            longest = max(longest, len(lines))
            start = min(self.scroll, max(0, len(lines)-self.page))
            for y, part in enumerate(lines[start:start+self.page], 6):
                put(y, x, part, 'text')
        self.scroll = min(self.scroll, max(0, longest-self.page))
